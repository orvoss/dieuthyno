import Foundation

/// Logical grouping for presenting USB HID keys in picker menus.
public enum HIDKeyCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case modifiers
    case editing
    case navigation
    case functionKeys

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .modifiers:
            return "Modifiers"
        case .editing:
            return "Core & Editing"
        case .navigation:
            return "Navigation"
        case .functionKeys:
            return "Function Keys"
        }
    }
}

/// 64-bit macOS HID Usage ID (`(usagePage << 32) | usage`) used by IOKit `UserKeyMapping`
/// and `hidutil`.
public struct HIDKeyCode: RawRepresentable, Hashable, Codable, Sendable, Identifiable, Comparable {
    public let rawValue: UInt64

    public var id: UInt64 { rawValue }

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(UInt64.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func < (lhs: HIDKeyCode, rhs: HIDKeyCode) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    // MARK: - Modifiers & Special Apple Keys

    public static let capsLock      = HIDKeyCode(rawValue: 0x700000039)
    public static let leftControl   = HIDKeyCode(rawValue: 0x7000000E0)
    public static let leftShift     = HIDKeyCode(rawValue: 0x7000000E1)
    public static let leftOption    = HIDKeyCode(rawValue: 0x7000000E2)
    public static let leftCommand   = HIDKeyCode(rawValue: 0x7000000E3)
    public static let rightControl  = HIDKeyCode(rawValue: 0x7000000E4)
    public static let rightShift    = HIDKeyCode(rawValue: 0x7000000E5)
    public static let rightOption   = HIDKeyCode(rawValue: 0x7000000E6)
    public static let rightCommand  = HIDKeyCode(rawValue: 0x7000000E7)
    public static let fnGlobe       = HIDKeyCode(rawValue: 0xFF00000003)

    // MARK: - Core & Editing Keys

    public static let escape          = HIDKeyCode(rawValue: 0x700000029)
    public static let tab             = HIDKeyCode(rawValue: 0x70000002B)
    public static let returnKey       = HIDKeyCode(rawValue: 0x700000028)
    public static let space           = HIDKeyCode(rawValue: 0x70000002C)
    public static let backspace       = HIDKeyCode(rawValue: 0x70000002A)
    public static let forwardDelete   = HIDKeyCode(rawValue: 0x70000004C)
    public static let graveAccent     = HIDKeyCode(rawValue: 0x700000035)
    public static let isoSection      = HIDKeyCode(rawValue: 0x700000064)
    public static let applicationMenu = HIDKeyCode(rawValue: 0x700000065)
    public static let insert          = HIDKeyCode(rawValue: 0x700000049)

    // MARK: - Navigation Keys

    public static let leftArrow  = HIDKeyCode(rawValue: 0x700000050)
    public static let rightArrow = HIDKeyCode(rawValue: 0x70000004F)
    public static let upArrow    = HIDKeyCode(rawValue: 0x700000052)
    public static let downArrow  = HIDKeyCode(rawValue: 0x700000051)
    public static let home       = HIDKeyCode(rawValue: 0x70000004A)
    public static let end        = HIDKeyCode(rawValue: 0x70000004D)
    public static let pageUp     = HIDKeyCode(rawValue: 0x70000004B)
    public static let pageDown   = HIDKeyCode(rawValue: 0x70000004E)

    // MARK: - Function Keys (F1-F20)

    public static let f1  = HIDKeyCode(rawValue: 0x70000003A)
    public static let f2  = HIDKeyCode(rawValue: 0x70000003B)
    public static let f3  = HIDKeyCode(rawValue: 0x70000003C)
    public static let f4  = HIDKeyCode(rawValue: 0x70000003D)
    public static let f5  = HIDKeyCode(rawValue: 0x70000003E)
    public static let f6  = HIDKeyCode(rawValue: 0x70000003F)
    public static let f7  = HIDKeyCode(rawValue: 0x700000040)
    public static let f8  = HIDKeyCode(rawValue: 0x700000041)
    public static let f9  = HIDKeyCode(rawValue: 0x700000042)
    public static let f10 = HIDKeyCode(rawValue: 0x700000043)
    public static let f11 = HIDKeyCode(rawValue: 0x700000044)
    public static let f12 = HIDKeyCode(rawValue: 0x700000045)
    public static let f13 = HIDKeyCode(rawValue: 0x700000068)
    public static let f14 = HIDKeyCode(rawValue: 0x700000069)
    public static let f15 = HIDKeyCode(rawValue: 0x70000006A)
    public static let f16 = HIDKeyCode(rawValue: 0x70000006B)
    public static let f17 = HIDKeyCode(rawValue: 0x70000006C)
    public static let f18 = HIDKeyCode(rawValue: 0x70000006D)
    public static let f19 = HIDKeyCode(rawValue: 0x70000006E)
    public static let f20 = HIDKeyCode(rawValue: 0x70000006F)

    // MARK: - Catalog Metadata

    public struct CatalogEntry: Identifiable, Equatable, Hashable, Sendable {
        public let code: HIDKeyCode
        public let displayName: String
        public let shortLabel: String
        public let category: HIDKeyCategory

        public var id: UInt64 { code.rawValue }

        public init(
            code: HIDKeyCode,
            displayName: String,
            shortLabel: String,
            category: HIDKeyCategory
        ) {
            self.code = code
            self.displayName = displayName
            self.shortLabel = shortLabel
            self.category = category
        }
    }

    public static let catalogEntries: [CatalogEntry] = [
        // Modifiers
        CatalogEntry(code: .capsLock, displayName: "Caps Lock", shortLabel: "⇪", category: .modifiers),
        CatalogEntry(code: .leftControl, displayName: "Left Control", shortLabel: "L⌃", category: .modifiers),
        CatalogEntry(code: .leftShift, displayName: "Left Shift", shortLabel: "L⇧", category: .modifiers),
        CatalogEntry(code: .leftOption, displayName: "Left Option", shortLabel: "L⌥", category: .modifiers),
        CatalogEntry(code: .leftCommand, displayName: "Left Command", shortLabel: "L⌘", category: .modifiers),
        CatalogEntry(code: .rightControl, displayName: "Right Control", shortLabel: "R⌃", category: .modifiers),
        CatalogEntry(code: .rightShift, displayName: "Right Shift", shortLabel: "R⇧", category: .modifiers),
        CatalogEntry(code: .rightOption, displayName: "Right Option", shortLabel: "R⌥", category: .modifiers),
        CatalogEntry(code: .rightCommand, displayName: "Right Command", shortLabel: "R⌘", category: .modifiers),
        CatalogEntry(code: .fnGlobe, displayName: "Fn / Globe", shortLabel: "🌐", category: .modifiers),

        // Core & Editing
        CatalogEntry(code: .escape, displayName: "Escape", shortLabel: "⎋", category: .editing),
        CatalogEntry(code: .tab, displayName: "Tab", shortLabel: "⇥", category: .editing),
        CatalogEntry(code: .returnKey, displayName: "Return", shortLabel: "↩", category: .editing),
        CatalogEntry(code: .space, displayName: "Space", shortLabel: "Space", category: .editing),
        CatalogEntry(code: .backspace, displayName: "Delete (Backspace)", shortLabel: "⌫", category: .editing),
        CatalogEntry(code: .forwardDelete, displayName: "Forward Delete", shortLabel: "⌦", category: .editing),
        CatalogEntry(code: .graveAccent, displayName: "Grave / Backtick (`)", shortLabel: "`", category: .editing),
        CatalogEntry(code: .isoSection, displayName: "Section (§ / ±)", shortLabel: "§", category: .editing),
        CatalogEntry(code: .applicationMenu, displayName: "Application / Menu", shortLabel: "Menu", category: .editing),
        CatalogEntry(code: .insert, displayName: "Insert", shortLabel: "Ins", category: .editing),

        // Navigation
        CatalogEntry(code: .leftArrow, displayName: "Left Arrow", shortLabel: "←", category: .navigation),
        CatalogEntry(code: .rightArrow, displayName: "Right Arrow", shortLabel: "→", category: .navigation),
        CatalogEntry(code: .upArrow, displayName: "Up Arrow", shortLabel: "↑", category: .navigation),
        CatalogEntry(code: .downArrow, displayName: "Down Arrow", shortLabel: "↓", category: .navigation),
        CatalogEntry(code: .home, displayName: "Home", shortLabel: "↖", category: .navigation),
        CatalogEntry(code: .end, displayName: "End", shortLabel: "↘", category: .navigation),
        CatalogEntry(code: .pageUp, displayName: "Page Up", shortLabel: "⇞", category: .navigation),
        CatalogEntry(code: .pageDown, displayName: "Page Down", shortLabel: "⇟", category: .navigation),

        // Function Keys
        CatalogEntry(code: .f1, displayName: "F1", shortLabel: "F1", category: .functionKeys),
        CatalogEntry(code: .f2, displayName: "F2", shortLabel: "F2", category: .functionKeys),
        CatalogEntry(code: .f3, displayName: "F3", shortLabel: "F3", category: .functionKeys),
        CatalogEntry(code: .f4, displayName: "F4", shortLabel: "F4", category: .functionKeys),
        CatalogEntry(code: .f5, displayName: "F5", shortLabel: "F5", category: .functionKeys),
        CatalogEntry(code: .f6, displayName: "F6", shortLabel: "F6", category: .functionKeys),
        CatalogEntry(code: .f7, displayName: "F7", shortLabel: "F7", category: .functionKeys),
        CatalogEntry(code: .f8, displayName: "F8", shortLabel: "F8", category: .functionKeys),
        CatalogEntry(code: .f9, displayName: "F9", shortLabel: "F9", category: .functionKeys),
        CatalogEntry(code: .f10, displayName: "F10", shortLabel: "F10", category: .functionKeys),
        CatalogEntry(code: .f11, displayName: "F11", shortLabel: "F11", category: .functionKeys),
        CatalogEntry(code: .f12, displayName: "F12", shortLabel: "F12", category: .functionKeys),
        CatalogEntry(code: .f13, displayName: "F13", shortLabel: "F13", category: .functionKeys),
        CatalogEntry(code: .f14, displayName: "F14", shortLabel: "F14", category: .functionKeys),
        CatalogEntry(code: .f15, displayName: "F15", shortLabel: "F15", category: .functionKeys),
        CatalogEntry(code: .f16, displayName: "F16", shortLabel: "F16", category: .functionKeys),
        CatalogEntry(code: .f17, displayName: "F17", shortLabel: "F17", category: .functionKeys),
        CatalogEntry(code: .f18, displayName: "F18", shortLabel: "F18", category: .functionKeys),
        CatalogEntry(code: .f19, displayName: "F19", shortLabel: "F19", category: .functionKeys),
        CatalogEntry(code: .f20, displayName: "F20", shortLabel: "F20", category: .functionKeys)
    ]

    private static let entriesByRawValue: [UInt64: CatalogEntry] = Dictionary(
        uniqueKeysWithValues: catalogEntries.map { ($0.code.rawValue, $0) }
    )

    public static let catalog: [HIDKeyCode] = catalogEntries.map(\.code)

    public static func catalogEntries(in category: HIDKeyCategory) -> [CatalogEntry] {
        catalogEntries.filter { $0.category == category }
    }

    public var hexString: String {
        String(format: "0x%llX", rawValue)
    }

    public var displayName: String {
        Self.entriesByRawValue[rawValue]?.displayName ?? "HID \(hexString)"
    }

    public var shortLabel: String {
        Self.entriesByRawValue[rawValue]?.shortLabel ?? hexString
    }

    public var category: HIDKeyCategory? {
        Self.entriesByRawValue[rawValue]?.category
    }
}
