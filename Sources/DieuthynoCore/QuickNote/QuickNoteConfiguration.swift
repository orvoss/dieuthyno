import Foundation

/// Where the floating note appears each time it is opened.
public enum QuickNotePlacement: String, Codable, CaseIterable, Identifiable, Sendable {
    case centerOfActiveScreen
    case rememberLastPosition
    case nearCursor

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .centerOfActiveScreen: return "Center of Active Screen"
        case .rememberLastPosition: return "Remember Last Position"
        case .nearCursor: return "Near Cursor"
        }
    }
}

/// Persistent user configuration for the Quick Note utility.
public struct QuickNoteConfiguration: Codable, Equatable, Sendable {
    public static let minFontSize = 11.0
    public static let maxFontSize = 24.0
    public static let defaultFontSize = 14.0

    public static let minPanelWidth = 280.0
    public static let maxPanelWidth = 900.0
    public static let defaultPanelWidth = 420.0

    public static let minPanelHeight = 180.0
    public static let maxPanelHeight = 700.0
    public static let defaultPanelHeight = 280.0

    /// Default shortcut: ⌥⌘N (`N` is virtual key code 45).
    public static let defaultToggleShortcut = GlobalHotkey(keyCode: 45, modifiers: [.option, .command])

    /// Whether the Quick Note utility (and its global shortcut) is active.
    public var isEnabled: Bool

    /// Global shortcut that opens (and closes) the note. `nil` means no shortcut is registered.
    public var toggleShortcut: GlobalHotkey?

    /// Editor font size in points (`11...24`), defaulting to `14`.
    public var fontSize: Double {
        didSet { fontSize = Self.clampFontSize(fontSize) }
    }

    /// Use a monospaced font for the note body.
    public var useMonospaceFont: Bool

    /// Hide the note (saving it first) as soon as it loses focus.
    public var dismissOnBlur: Bool

    /// Hide the note (saving it first) when Escape is pressed.
    public var dismissOnEscape: Bool

    /// When `true`, clicking the utility tile or pinned menu bar icon opens the note directly
    /// instead of showing the popover.
    public var openNoteOnTileClick: Bool

    /// Panel width in points (`280...900`), defaulting to `420`.
    public var panelWidth: Double {
        didSet { panelWidth = Self.clampPanelWidth(panelWidth) }
    }

    /// Panel height in points (`180...700`), defaulting to `280`.
    public var panelHeight: Double {
        didSet { panelHeight = Self.clampPanelHeight(panelHeight) }
    }

    public var placement: QuickNotePlacement

    /// Last bottom-left panel origin, used by `.rememberLastPosition`.
    public var lastOriginX: Double?
    public var lastOriginY: Double?

    /// Custom note file path. Empty uses `~/Library/Application Support/dieuthyno/quick-note.md`.
    public var customFilePath: String

    public init(
        isEnabled: Bool = true,
        toggleShortcut: GlobalHotkey? = QuickNoteConfiguration.defaultToggleShortcut,
        fontSize: Double = QuickNoteConfiguration.defaultFontSize,
        useMonospaceFont: Bool = false,
        dismissOnBlur: Bool = true,
        dismissOnEscape: Bool = true,
        openNoteOnTileClick: Bool = false,
        panelWidth: Double = QuickNoteConfiguration.defaultPanelWidth,
        panelHeight: Double = QuickNoteConfiguration.defaultPanelHeight,
        placement: QuickNotePlacement = .centerOfActiveScreen,
        lastOriginX: Double? = nil,
        lastOriginY: Double? = nil,
        customFilePath: String = ""
    ) {
        self.isEnabled = isEnabled
        self.toggleShortcut = toggleShortcut
        self.fontSize = Self.clampFontSize(fontSize)
        self.useMonospaceFont = useMonospaceFont
        self.dismissOnBlur = dismissOnBlur
        self.dismissOnEscape = dismissOnEscape
        self.openNoteOnTileClick = openNoteOnTileClick
        self.panelWidth = Self.clampPanelWidth(panelWidth)
        self.panelHeight = Self.clampPanelHeight(panelHeight)
        self.placement = placement
        self.lastOriginX = lastOriginX
        self.lastOriginY = lastOriginY
        self.customFilePath = customFilePath
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case toggleShortcut
        case fontSize
        case useMonospaceFont
        case dismissOnBlur
        case dismissOnEscape
        case openNoteOnTileClick
        case panelWidth
        case panelHeight
        case placement
        case lastOriginX
        case lastOriginY
        case customFilePath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true

        // A missing key means "use the default shortcut"; an explicit null means the user cleared it.
        if container.contains(.toggleShortcut) {
            self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        } else {
            self.toggleShortcut = Self.defaultToggleShortcut
        }

        let decodedFontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? Self.defaultFontSize
        self.fontSize = Self.clampFontSize(decodedFontSize)
        self.useMonospaceFont = try container.decodeIfPresent(Bool.self, forKey: .useMonospaceFont) ?? false
        self.dismissOnBlur = try container.decodeIfPresent(Bool.self, forKey: .dismissOnBlur) ?? true
        self.dismissOnEscape = try container.decodeIfPresent(Bool.self, forKey: .dismissOnEscape) ?? true
        self.openNoteOnTileClick = try container.decodeIfPresent(Bool.self, forKey: .openNoteOnTileClick) ?? false
        let decodedWidth = try container.decodeIfPresent(Double.self, forKey: .panelWidth) ?? Self.defaultPanelWidth
        self.panelWidth = Self.clampPanelWidth(decodedWidth)
        let decodedHeight = try container.decodeIfPresent(Double.self, forKey: .panelHeight) ?? Self.defaultPanelHeight
        self.panelHeight = Self.clampPanelHeight(decodedHeight)
        // An unknown raw value (for example from a newer build) falls back to the default placement.
        self.placement = (try? container.decodeIfPresent(QuickNotePlacement.self, forKey: .placement))
            ?? .centerOfActiveScreen
        self.lastOriginX = try container.decodeIfPresent(Double.self, forKey: .lastOriginX)
        self.lastOriginY = try container.decodeIfPresent(Double.self, forKey: .lastOriginY)
        self.customFilePath = try container.decodeIfPresent(String.self, forKey: .customFilePath) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        // Encoded explicitly (as null when cleared) so a cleared shortcut survives a reload.
        try container.encode(toggleShortcut, forKey: .toggleShortcut)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(useMonospaceFont, forKey: .useMonospaceFont)
        try container.encode(dismissOnBlur, forKey: .dismissOnBlur)
        try container.encode(dismissOnEscape, forKey: .dismissOnEscape)
        try container.encode(openNoteOnTileClick, forKey: .openNoteOnTileClick)
        try container.encode(panelWidth, forKey: .panelWidth)
        try container.encode(panelHeight, forKey: .panelHeight)
        try container.encode(placement, forKey: .placement)
        try container.encodeIfPresent(lastOriginX, forKey: .lastOriginX)
        try container.encodeIfPresent(lastOriginY, forKey: .lastOriginY)
        try container.encode(customFilePath, forKey: .customFilePath)
    }

    // MARK: - Derived

    /// Remembered panel origin, available only when both coordinates are finite.
    public var lastOrigin: QuickNotePoint? {
        guard let x = lastOriginX, let y = lastOriginY, x.isFinite, y.isFinite else { return nil }
        return QuickNotePoint(x: x, y: y)
    }

    // MARK: - Clamping

    public static func clampFontSize(_ value: Double) -> Double {
        clamp(value, min: minFontSize, max: maxFontSize, fallback: defaultFontSize)
    }

    public static func clampPanelWidth(_ value: Double) -> Double {
        clamp(value, min: minPanelWidth, max: maxPanelWidth, fallback: defaultPanelWidth)
    }

    public static func clampPanelHeight(_ value: Double) -> Double {
        clamp(value, min: minPanelHeight, max: maxPanelHeight, fallback: defaultPanelHeight)
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, lower), upper)
    }
}
