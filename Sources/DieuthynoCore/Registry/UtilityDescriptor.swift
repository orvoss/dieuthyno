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
        searchKeywords: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.category = category ?? Self.defaultCategory(for: id)
        self.searchKeywords = searchKeywords ?? Self.defaultSearchKeywords(for: id)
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

    /// Everyday words and well-known app names people search for that a utility's name and subtitle miss.
    /// Used when a descriptor does not specify its own keywords.
    public static func defaultSearchKeywords(for id: String) -> [String] {
        switch id {
        case "force-click-middle-click":
            return ["trackpad", "middle click", "haptic", "new tab"]
        case "mouse-fix":
            return ["scroll", "scroll direction", "natural scrolling", "wheel", "acceleration", "side buttons", "logitech"]
        case "key-remaps":
            return ["caps lock", "escape", "fn", "globe key", "keyboard", "shortcut"]
        case "keyboard-lock":
            return ["clean", "wipe", "disable keyboard"]
        case "window-snap":
            return ["rectangle", "magnet", "tile", "tiling", "split screen", "maximize", "maximise", "halves", "thirds", "center window"]
        case "window-switcher":
            return ["alt tab", "app switcher", "minimized windows"]
        case "display-control":
            return ["ddc", "contrast", "dim", "dimming", "screen", "monitorcontrol"]
        case "menu-bar-hider":
            return ["bartender", "ice", "hidden bar", "declutter", "status icons"]
        case "battery-charge-limit":
            return ["aldente", "80%", "power", "top up"]
        case "system-telemetry":
            return ["stats", "istat", "ram", "watts", "temperature", "bandwidth", "activity monitor", "battery health", "cycle count"]
        case "usb-cable":
            return ["charger", "thunderbolt", "magsafe", "watts", "cable tester", "usb-pd"]
        case "keep-awake":
            return ["caffeine", "caffeinate", "amphetamine", "insomnia", "stay awake"]
        case "audio-control":
            return ["microphone", "mute", "sound", "speaker", "headphones", "airpods", "input device", "output device"]
        case "file-shelf":
            return ["dropover", "yoink", "drop", "stash", "temporary files"]
        case "maccy-clipboard":
            return ["copy", "paste", "pasteboard"]
        case "quick-note":
            return ["memo", "jot", "text", "sticky"]
        case "quick-system-toggles":
            return ["dark mode", "light mode", "appearance", "hidden files", "dotfiles", "desktop icons", "lock screen", "sleep display", "cmd q", "quit"]
        case "screen-capture-tools":
            return ["screenshot", "copy text", "text recognition", "textsniper", "hex", "rgb", "colour", "eyedropper"]
        case "fotmob":
            return ["football", "soccer", "match", "team"]
        case "airdrop":
            return ["share", "send files", "everyone", "contacts only"]
        case "bluetooth":
            return ["airpods", "headphones", "magic mouse", "wireless"]
        case "tailscale":
            return ["wireguard", "tailnet", "connect"]
        case "deskflow":
            return ["synergy", "barrier", "kvm"]
        case "speedtest":
            return ["internet", "bandwidth", "mbps", "ping", "latency", "wifi", "wi-fi"]
        case "notch":
            return ["now playing", "music", "calendar", "mirror", "camera", "ai usage", "proton pass", "matrix"]
        default:
            return []
        }
    }

    /// Search relevance, lower is better: name prefix (0), elsewhere in the name (1), then
    /// subtitle, category and keywords (2). `nil` when nothing matches.
    public func searchRank(for searchText: String) -> Int? {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return 0 }
        let names = [name, shortName]
        if names.contains(where: { $0.range(of: query, options: [.caseInsensitive, .anchored]) != nil }) {
            return 0
        }
        if names.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return 1
        }
        return matches(searchText: query) ? 2 : nil
    }

    /// Case-insensitive match against name, subtitle, category and keywords.
    public func matches(searchText: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let haystack = [name, shortName, subtitle, category.title] + searchKeywords
        return haystack.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
