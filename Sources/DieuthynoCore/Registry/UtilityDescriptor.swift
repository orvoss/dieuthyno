import Foundation

public enum UtilityHealthState: Equatable, Sendable {
    case active
    case disabled
    case needsPermission(String)
    case error(String)

    public var isHealthyActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var needsAttention: Bool {
        switch self {
        case .needsPermission, .error:
            return true
        case .active, .disabled:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .active:
            return "Active"
        case .disabled:
            return "Off"
        case .needsPermission(let detail):
            return detail
        case .error(let message):
            return message
        }
    }
}

public enum UtilityCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case inputAndPointer
    case windowsAndDisplay
    case powerAndHardware
    case productivityAndFiles
    case networkAndDevices
    case notch

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inputAndPointer: return "Input & Pointer"
        case .windowsAndDisplay: return "Windows & Display"
        case .powerAndHardware: return "Power & Hardware"
        case .productivityAndFiles: return "Productivity & Files"
        case .networkAndDevices: return "Network & Devices"
        case .notch: return "Notch"
        }
    }

    public var symbolName: String {
        switch self {
        case .inputAndPointer: return "hand.tap"
        case .windowsAndDisplay: return "macwindow.on.rectangle"
        case .powerAndHardware: return "bolt.fill"
        case .productivityAndFiles: return "tray.full"
        case .networkAndDevices: return "antenna.radiowaves.left.and.right"
        case .notch: return "macbook.gen2"
        }
    }
}

public struct UtilityDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let shortName: String
    public let subtitle: String
    public let symbolName: String
    public let category: UtilityCategory
    public let searchKeywords: [String]

    public init(
        id: String,
        name: String,
        shortName: String,
        subtitle: String,
        symbolName: String,
        category: UtilityCategory? = nil,
        searchKeywords: [String] = []
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.category = category ?? Self.defaultCategory(for: id)
        self.searchKeywords = searchKeywords
    }

    /// Category used for sidebar grouping when a descriptor does not specify one explicitly.
    public static func defaultCategory(for id: String) -> UtilityCategory {
        switch id {
        case "force-click-middle-click", "mouse-fix", "key-remaps", "keyboard-lock":
            return .inputAndPointer
        case "window-snap", "window-switcher", "display-control", "menu-bar-hider":
            return .windowsAndDisplay
        case "battery-charge-limit", "system-telemetry", "usb-cable", "keep-awake", "audio-control":
            return .powerAndHardware
        case "file-shelf", "maccy-clipboard", "quick-note", "quick-system-toggles", "screen-capture-tools", "fotmob":
            return .productivityAndFiles
        case "airdrop", "bluetooth", "tailscale", "deskflow", "speedtest":
            return .networkAndDevices
        case "notch":
            return .notch
        default:
            return .productivityAndFiles
        }
    }

    /// Case-insensitive match against name, subtitle, category and keywords.
    public func matches(searchText: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let haystack = [name, shortName, subtitle, category.title] + searchKeywords
        return haystack.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
