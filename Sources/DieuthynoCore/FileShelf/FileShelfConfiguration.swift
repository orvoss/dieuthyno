import Foundation

/// Screen edge (or cursor-relative position) where the floating File Shelf appears.
public enum ShelfEdge: String, Codable, CaseIterable, Identifiable, Sendable {
    case nearCursor
    case left
    case right
    case top
    case bottom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nearCursor: return "Near Cursor"
        case .left: return "Left Edge"
        case .right: return "Right Edge"
        case .top: return "Top Edge"
        case .bottom: return "Bottom Edge"
        }
    }

    /// `true` when the shelf lays out horizontally along the top or bottom edge.
    public var isHorizontal: Bool {
        switch self {
        case .top, .bottom:
            return true
        case .left, .right, .nearCursor:
            return false
        }
    }
}

/// Preset panel dimensions for the File Shelf.
public enum ShelfSizePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .large: return "Large"
        }
    }

    /// Default floating shelf card width (compact Dropover-style squircle for vertical/cursor mode,
    /// sleek horizontal strip for top/bottom edge mode).
    public func panelWidth(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            switch self {
            case .compact: return 360
            case .standard: return 460
            case .large: return 580
            }
        } else {
            switch self {
            case .compact: return 172
            case .standard: return 200
            case .large: return 236
            }
        }
    }

    /// Default floating shelf card height.
    public func panelHeight(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            switch self {
            case .compact: return 152
            case .standard: return 168
            case .large: return 192
            }
        } else {
            switch self {
            case .compact: return 184
            case .standard: return 214
            case .large: return 252
            }
        }
    }

    /// Expanded list panel width when inspecting individual items in a multi-item shelf.
    public func expandedPanelWidth(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            return panelWidth(for: edge)
        }
        switch self {
        case .compact: return 244
        case .standard: return 276
        case .large: return 320
        }
    }

    /// Expanded list panel height when inspecting individual items in a multi-item shelf.
    public func expandedPanelHeight(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            return panelHeight(for: edge)
        }
        switch self {
        case .compact: return 300
        case .standard: return 356
        case .large: return 432
        }
    }
}

/// Modifier key that reveals the File Shelf when held during an active drag.
public enum ShelfDragModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case option
    case command
    case shift
    case control

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .option: return "Option (⌥)"
        case .command: return "Command (⌘)"
        case .shift: return "Shift (⇧)"
        case .control: return "Control (⌃)"
        }
    }

    public var symbol: String {
        switch self {
        case .option: return "⌥"
        case .command: return "⌘"
        case .shift: return "⇧"
        case .control: return "⌃"
        }
    }
}

/// Multi-display placement behavior for the floating File Shelf.
public enum ShelfDisplayFollowMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case followCursor
    case primaryDisplay

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followCursor: return "Follow Cursor Display"
        case .primaryDisplay: return "Primary Display Only"
        }
    }
}

/// Persistent user configuration for the File Shelf utility.
public struct FileShelfConfiguration: Codable, Equatable, Sendable {
    /// Schema version used to migrate legacy v1 edge-docked defaults to cursor-relative floating shelves.
    public static let currentConfigVersion = 2

    /// Default global toggle shortcut: ⌥⌘F (`F` is virtual key code 3).
    public static let defaultToggleShortcut = GlobalHotkey(keyCode: 3, modifiers: [.option, .command])

    public static let minEdgeHoverThresholdPoints = 4.0
    public static let maxEdgeHoverThresholdPoints = 48.0
    public static let defaultEdgeHoverThresholdPoints = 12.0

    public static let minAutoExpireMinutes = 0
    public static let maxAutoExpireMinutes = 10_080 // 7 days
    public static let supportedAutoExpireMinutes: [Int] = [0, 15, 30, 60, 240]

    /// Whether the File Shelf utility is active.
    public var isEnabled: Bool

    /// Global shortcut to toggle the floating shelf. `nil` disables the shortcut.
    public var toggleShortcut: GlobalHotkey?

    /// Reveal the shelf when dragging near the configured screen edge.
    public var revealOnEdgeHoverDuringDrag: Bool

    /// Reveal the shelf when shaking the pointer rapidly during a drag.
    public var revealOnShakeDuringDrag: Bool

    /// Reveal the shelf when holding `dragRevealModifier` during a drag.
    public var revealOnModifierDuringDrag: Bool

    /// Which modifier key triggers reveal when `revealOnModifierDuringDrag` is enabled.
    public var dragRevealModifier: ShelfDragModifier

    /// Distance in points from the screen edge that triggers edge-hover reveal.
    public var edgeHoverThresholdPoints: Double {
        didSet { edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(edgeHoverThresholdPoints) }
    }

    /// Preferred screen edge or cursor-relative placement.
    public var preferredEdge: ShelfEdge

    /// Preset panel dimensions.
    public var sizePreset: ShelfSizePreset

    /// Whether the shelf follows the display containing the cursor or stays on the primary display.
    public var displayFollowMode: ShelfDisplayFollowMode

    /// Automatically remove staged items after they are successfully dragged out.
    public var removeAfterDragOut: Bool

    /// Automatically hide the floating panel when the last item is removed.
    public var autoHideWhenEmpty: Bool

    /// Minutes after which staged items expire (`0` = never expire).
    public var autoExpireMinutes: Int {
        didSet { autoExpireMinutes = Self.clampAutoExpireMinutes(autoExpireMinutes) }
    }

    /// Persist staged item references to disk across app restarts.
    public var persistAcrossRestarts: Bool

    /// Group multi-file drops (2+ items dropped simultaneously) into a single stack.
    public var groupMultiFileDrops: Bool

    /// Clicking the File Shelf tile or pinned menu bar icon toggles the shelf directly.
    public var openShelfOnTileClick: Bool

    /// Show the Quick Send lightning button below the floating File Shelf card.
    public var showQuickSendDock: Bool

    /// Ordered Quick Send targets shown when expanding the Quick Send dock.
    public var quickSendActions: [ShelfQuickAction] {
        didSet { quickSendActions = ShelfQuickAction.sanitized(quickSendActions) }
    }

    public init(
        isEnabled: Bool = true,
        toggleShortcut: GlobalHotkey? = FileShelfConfiguration.defaultToggleShortcut,
        revealOnEdgeHoverDuringDrag: Bool = false,
        revealOnShakeDuringDrag: Bool = true,
        revealOnModifierDuringDrag: Bool = false,
        dragRevealModifier: ShelfDragModifier = .option,
        edgeHoverThresholdPoints: Double = FileShelfConfiguration.defaultEdgeHoverThresholdPoints,
        preferredEdge: ShelfEdge = .nearCursor,
        sizePreset: ShelfSizePreset = .standard,
        displayFollowMode: ShelfDisplayFollowMode = .followCursor,
        removeAfterDragOut: Bool = true,
        autoHideWhenEmpty: Bool = true,
        autoExpireMinutes: Int = 0,
        persistAcrossRestarts: Bool = true,
        groupMultiFileDrops: Bool = true,
        openShelfOnTileClick: Bool = false,
        showQuickSendDock: Bool = true,
        quickSendActions: [ShelfQuickAction] = ShelfQuickAction.defaultActions
    ) {
        self.isEnabled = isEnabled
        self.toggleShortcut = toggleShortcut
        self.revealOnEdgeHoverDuringDrag = revealOnEdgeHoverDuringDrag
        self.revealOnShakeDuringDrag = revealOnShakeDuringDrag
        self.revealOnModifierDuringDrag = revealOnModifierDuringDrag
        self.dragRevealModifier = dragRevealModifier
        self.edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(edgeHoverThresholdPoints)
        self.preferredEdge = preferredEdge
        self.sizePreset = sizePreset
        self.displayFollowMode = displayFollowMode
        self.removeAfterDragOut = removeAfterDragOut
        self.autoHideWhenEmpty = autoHideWhenEmpty
        self.autoExpireMinutes = Self.clampAutoExpireMinutes(autoExpireMinutes)
        self.persistAcrossRestarts = persistAcrossRestarts
        self.groupMultiFileDrops = groupMultiFileDrops
        self.openShelfOnTileClick = openShelfOnTileClick
        self.showQuickSendDock = showQuickSendDock
        self.quickSendActions = ShelfQuickAction.sanitized(quickSendActions)
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case configVersion
        case isEnabled
        case toggleShortcut
        case revealOnEdgeHoverDuringDrag
        case revealOnShakeDuringDrag
        case revealOnModifierDuringDrag
        case dragRevealModifier
        case edgeHoverThresholdPoints
        case preferredEdge
        case sizePreset
        case displayFollowMode
        case removeAfterDragOut
        case autoHideWhenEmpty
        case autoExpireMinutes
        case persistAcrossRestarts
        case groupMultiFileDrops
        case openShelfOnTileClick
        case showQuickSendDock
        case quickSendActions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .configVersion) ?? 1

        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true

        if container.contains(.toggleShortcut) {
            self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        } else {
            self.toggleShortcut = Self.defaultToggleShortcut
        }

        let decodedEdgeHover = try container.decodeIfPresent(Bool.self, forKey: .revealOnEdgeHoverDuringDrag) ?? false
        self.revealOnShakeDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .revealOnShakeDuringDrag) ?? true
        self.revealOnModifierDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .revealOnModifierDuringDrag) ?? false
        self.dragRevealModifier = (try? container.decodeIfPresent(ShelfDragModifier.self, forKey: .dragRevealModifier)) ?? .option

        let decodedThreshold = try container.decodeIfPresent(Double.self, forKey: .edgeHoverThresholdPoints)
            ?? Self.defaultEdgeHoverThresholdPoints
        self.edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(decodedThreshold)

        let decodedEdge = (try? container.decodeIfPresent(ShelfEdge.self, forKey: .preferredEdge)) ?? .nearCursor
        if decodedVersion < Self.currentConfigVersion {
            // Migrate legacy v1 edge-docked defaults (.right + edge hover) to floating near-cursor mode.
            self.preferredEdge = decodedEdge == .right ? .nearCursor : decodedEdge
            self.revealOnEdgeHoverDuringDrag = (decodedEdge == .right && decodedEdgeHover && self.revealOnShakeDuringDrag)
                ? false
                : decodedEdgeHover
        } else {
            self.preferredEdge = decodedEdge
            self.revealOnEdgeHoverDuringDrag = decodedEdgeHover
        }

        self.sizePreset = (try? container.decodeIfPresent(ShelfSizePreset.self, forKey: .sizePreset)) ?? .standard
        self.displayFollowMode = (try? container.decodeIfPresent(ShelfDisplayFollowMode.self, forKey: .displayFollowMode)) ?? .followCursor

        self.removeAfterDragOut = try container.decodeIfPresent(Bool.self, forKey: .removeAfterDragOut) ?? true
        self.autoHideWhenEmpty = try container.decodeIfPresent(Bool.self, forKey: .autoHideWhenEmpty) ?? true
        let decodedExpire = try container.decodeIfPresent(Int.self, forKey: .autoExpireMinutes) ?? 0
        self.autoExpireMinutes = Self.clampAutoExpireMinutes(decodedExpire)
        self.persistAcrossRestarts = try container.decodeIfPresent(Bool.self, forKey: .persistAcrossRestarts) ?? true
        self.groupMultiFileDrops = try container.decodeIfPresent(Bool.self, forKey: .groupMultiFileDrops) ?? true
        self.openShelfOnTileClick = try container.decodeIfPresent(Bool.self, forKey: .openShelfOnTileClick) ?? false
        self.showQuickSendDock = try container.decodeIfPresent(Bool.self, forKey: .showQuickSendDock) ?? true
        if container.contains(.quickSendActions) {
            if let decodedActions = try? container.decode(LossyShelfQuickActionArray.self, forKey: .quickSendActions) {
                self.quickSendActions = ShelfQuickAction.sanitized(decodedActions.elements)
            } else {
                self.quickSendActions = ShelfQuickAction.defaultActions
            }
        } else {
            self.quickSendActions = ShelfQuickAction.defaultActions
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentConfigVersion, forKey: .configVersion)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(toggleShortcut, forKey: .toggleShortcut)
        try container.encode(revealOnEdgeHoverDuringDrag, forKey: .revealOnEdgeHoverDuringDrag)
        try container.encode(revealOnShakeDuringDrag, forKey: .revealOnShakeDuringDrag)
        try container.encode(revealOnModifierDuringDrag, forKey: .revealOnModifierDuringDrag)
        try container.encode(dragRevealModifier, forKey: .dragRevealModifier)
        try container.encode(edgeHoverThresholdPoints, forKey: .edgeHoverThresholdPoints)
        try container.encode(preferredEdge, forKey: .preferredEdge)
        try container.encode(sizePreset, forKey: .sizePreset)
        try container.encode(displayFollowMode, forKey: .displayFollowMode)
        try container.encode(removeAfterDragOut, forKey: .removeAfterDragOut)
        try container.encode(autoHideWhenEmpty, forKey: .autoHideWhenEmpty)
        try container.encode(autoExpireMinutes, forKey: .autoExpireMinutes)
        try container.encode(persistAcrossRestarts, forKey: .persistAcrossRestarts)
        try container.encode(groupMultiFileDrops, forKey: .groupMultiFileDrops)
        try container.encode(openShelfOnTileClick, forKey: .openShelfOnTileClick)
        try container.encode(showQuickSendDock, forKey: .showQuickSendDock)
        try container.encode(quickSendActions, forKey: .quickSendActions)
    }

    // MARK: - Helpers

    public var hasAnyDragTriggerEnabled: Bool {
        revealOnEdgeHoverDuringDrag || revealOnShakeDuringDrag || revealOnModifierDuringDrag
    }

    public static func expireDisplayLabel(for minutes: Int) -> String {
        switch minutes {
        case ...0:
            return "Never"
        case 60:
            return "1 hour"
        case let m where m > 60 && m % 60 == 0:
            return "\(m / 60) hours"
        default:
            return "\(minutes) minutes"
        }
    }

    public static func clampEdgeHoverThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return defaultEdgeHoverThresholdPoints }
        return Swift.min(Swift.max(value, minEdgeHoverThresholdPoints), maxEdgeHoverThresholdPoints)
    }

    public static func clampAutoExpireMinutes(_ value: Int) -> Int {
        Swift.min(Swift.max(value, minAutoExpireMinutes), maxAutoExpireMinutes)
    }
}
