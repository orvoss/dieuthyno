import Foundation

/// Discoverability level stored in `com.apple.sharingd` (`DiscoverableMode`).
public enum AirDropDiscoverableMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "Off"
    case contactsOnly = "Contacts Only"
    case everyone = "Everyone"

    public var id: String { rawValue }

    /// Exact string stored by macOS `sharingd` under `com.apple.sharingd DiscoverableMode`.
    public var defaultsValue: String { rawValue }

    public var displayName: String {
        switch self {
        case .off:
            return "Receiving Off"
        case .contactsOnly:
            return "Contacts Only"
        case .everyone:
            return "Everyone"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off:
            return "Off"
        case .contactsOnly:
            return "Contacts"
        case .everyone:
            return "Everyone"
        }
    }

    public var detailText: String {
        switch self {
        case .off:
            return "No one can discover this Mac via AirDrop."
        case .contactsOnly:
            return "Only people in your contacts can send files to this Mac."
        case .everyone:
            return "Anyone nearby can discover and send files to this Mac."
        }
    }

    public var symbolName: String {
        switch self {
        case .off:
            return "antenna.radiowaves.left.and.right.slash"
        case .contactsOnly:
            return "person.2.fill"
        case .everyone:
            return "antenna.radiowaves.left.and.right"
        }
    }

    public var menuBarSymbolName: String {
        switch self {
        case .off:
            return "antenna.radiowaves.left.and.right.slash"
        case .contactsOnly, .everyone:
            return "antenna.radiowaves.left.and.right"
        }
    }

    /// Next mode when cycling via a keyboard shortcut.
    public var nextMode: AirDropDiscoverableMode {
        switch self {
        case .off:
            return .contactsOnly
        case .contactsOnly:
            return .everyone
        case .everyone:
            return .off
        }
    }

    /// Parses a raw string value read from `com.apple.sharingd DiscoverableMode` or `defaults`.
    public static func parse(defaultsValue: String?) -> AirDropDiscoverableMode? {
        guard let raw = defaultsValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }

        switch raw.lowercased() {
        case "off", "no one", "noone", "disabled", "none":
            return .off
        case "contacts only", "contactsonly", "contacts":
            return .contactsOnly
        case "everyone", "all", "anyone":
            return .everyone
        default:
            return nil
        }
    }

    /// Resolves a `com.apple.sharingd` value using macOS's default (`Contacts Only`) when unset.
    public static func resolve(defaultsValue: String?) -> AirDropDiscoverableMode {
        parse(defaultsValue: defaultsValue) ?? .contactsOnly
    }
}

/// Menu bar readout style when AirDrop is pinned directly to the macOS menu bar.
public enum AirDropMenuBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case iconOnly
    case countdownOnly
    case modeLabel

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly:
            return "Icon Only"
        case .countdownOnly:
            return "Auto-Revert Countdown"
        case .modeLabel:
            return "Discoverability Mode"
        }
    }
}

/// Persistent user configuration for the AirDrop utility.
public struct AirDropConfiguration: Codable, Equatable, Sendable {
    public static let minAutoRevertMinutes = 1
    public static let maxAutoRevertMinutes = 120
    public static let defaultAutoRevertMinutes = 10
    public static let supportedAutoRevertMinutes: [Int] = [5, 10, 15, 30, 60]

    public var isEnabled: Bool
    public var autoRevertEveryoneEnabled: Bool
    public var autoRevertMinutes: Int {
        didSet { autoRevertMinutes = Self.clampAutoRevertMinutes(autoRevertMinutes) }
    }
    public var autoRevertTargetMode: AirDropDiscoverableMode {
        didSet { autoRevertTargetMode = Self.normalizeAutoRevertTarget(autoRevertTargetMode) }
    }
    public var revertEveryoneOnSleep: Bool
    public var menuBarStyle: AirDropMenuBarStyle
    public var cycleModeShortcut: GlobalHotkey?
    public var sendFilesShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        autoRevertEveryoneEnabled: Bool = true,
        autoRevertMinutes: Int = defaultAutoRevertMinutes,
        autoRevertTargetMode: AirDropDiscoverableMode = .contactsOnly,
        revertEveryoneOnSleep: Bool = true,
        menuBarStyle: AirDropMenuBarStyle = .countdownOnly,
        cycleModeShortcut: GlobalHotkey? = nil,
        sendFilesShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.autoRevertEveryoneEnabled = autoRevertEveryoneEnabled
        self.autoRevertMinutes = Self.clampAutoRevertMinutes(autoRevertMinutes)
        self.autoRevertTargetMode = Self.normalizeAutoRevertTarget(autoRevertTargetMode)
        self.revertEveryoneOnSleep = revertEveryoneOnSleep
        self.menuBarStyle = menuBarStyle
        self.cycleModeShortcut = cycleModeShortcut
        self.sendFilesShortcut = sendFilesShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.autoRevertEveryoneEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoRevertEveryoneEnabled) ?? true
        let rawMinutes = try container.decodeIfPresent(Int.self, forKey: .autoRevertMinutes) ?? Self.defaultAutoRevertMinutes
        self.autoRevertMinutes = Self.clampAutoRevertMinutes(rawMinutes)

        if let rawTarget = try? container.decodeIfPresent(String.self, forKey: .autoRevertTargetMode),
           let parsedTarget = AirDropDiscoverableMode.parse(defaultsValue: rawTarget)
        {
            self.autoRevertTargetMode = Self.normalizeAutoRevertTarget(parsedTarget)
        } else {
            self.autoRevertTargetMode = .contactsOnly
        }

        self.revertEveryoneOnSleep = try container.decodeIfPresent(Bool.self, forKey: .revertEveryoneOnSleep) ?? true

        if let rawStyle = try? container.decodeIfPresent(String.self, forKey: .menuBarStyle),
           let parsedStyle = AirDropMenuBarStyle(rawValue: rawStyle)
        {
            self.menuBarStyle = parsedStyle
        } else {
            self.menuBarStyle = .countdownOnly
        }

        self.cycleModeShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .cycleModeShortcut)
        self.sendFilesShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .sendFilesShortcut)
    }

    public static func clampAutoRevertMinutes(_ value: Int) -> Int {
        min(max(value, minAutoRevertMinutes), maxAutoRevertMinutes)
    }

    public static func normalizeAutoRevertTarget(_ mode: AirDropDiscoverableMode) -> AirDropDiscoverableMode {
        mode == .everyone ? .contactsOnly : mode
    }
}

/// Immutable snapshot of current macOS AirDrop state and prerequisite radios.
public struct AirDropStatusSnapshot: Equatable, Sendable {
    public static let initial = AirDropStatusSnapshot(
        mode: .contactsOnly,
        isRestrictedByPolicy: false,
        isWiFiPoweredOn: nil,
        isBluetoothPoweredOn: nil,
        everyoneRevertDeadline: nil,
        lastUpdatedAt: nil
    )

    public var mode: AirDropDiscoverableMode
    public var isRestrictedByPolicy: Bool
    public var isWiFiPoweredOn: Bool?
    public var isBluetoothPoweredOn: Bool?
    public var everyoneRevertDeadline: Date?
    public var lastUpdatedAt: Date?

    public init(
        mode: AirDropDiscoverableMode = .contactsOnly,
        isRestrictedByPolicy: Bool = false,
        isWiFiPoweredOn: Bool? = nil,
        isBluetoothPoweredOn: Bool? = nil,
        everyoneRevertDeadline: Date? = nil,
        lastUpdatedAt: Date? = nil
    ) {
        self.mode = mode
        self.isRestrictedByPolicy = isRestrictedByPolicy
        self.isWiFiPoweredOn = isWiFiPoweredOn
        self.isBluetoothPoweredOn = isBluetoothPoweredOn
        self.everyoneRevertDeadline = everyoneRevertDeadline
        self.lastUpdatedAt = lastUpdatedAt
    }

    /// Ignores `lastUpdatedAt`, which changes on every read and would make every refresh look like a change.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mode == rhs.mode
            && lhs.isRestrictedByPolicy == rhs.isRestrictedByPolicy
            && lhs.isWiFiPoweredOn == rhs.isWiFiPoweredOn
            && lhs.isBluetoothPoweredOn == rhs.isBluetoothPoweredOn
            && lhs.everyoneRevertDeadline == rhs.everyoneRevertDeadline
    }

    /// True when either Wi-Fi or Bluetooth is known to be powered off.
    public var isMissingRequiredRadio: Bool {
        isWiFiPoweredOn == false || isBluetoothPoweredOn == false
    }

    /// Concise warning explaining missing prerequisite radios (Wi-Fi / Bluetooth) for AirDrop.
    public var missingRadioWarning: String? {
        switch (isWiFiPoweredOn, isBluetoothPoweredOn) {
        case (false, false):
            return "Wi-Fi and Bluetooth are off — AirDrop requires both."
        case (false, _):
            return "Wi-Fi is off — AirDrop requires Wi-Fi."
        case (_, false):
            return "Bluetooth is off — AirDrop requires Bluetooth."
        default:
            return nil
        }
    }
}

/// Classification of the current macOS pasteboard for one-click "Send Clipboard via AirDrop".
public enum AirDropClipboardKind: Equatable, Sendable {
    case empty
    case files(count: Int, firstName: String)
    case image
    case webURL(host: String)
    case text(preview: String)

    public var isShareable: Bool {
        self != .empty
    }

    public var summaryLabel: String {
        switch self {
        case .empty:
            return "Clipboard empty"
        case .files(let count, let firstName):
            if count <= 1 {
                return firstName
            }
            return "\(count) files"
        case .image:
            return "Image"
        case .webURL(let host):
            return host.isEmpty ? "Link" : host
        case .text(let preview):
            return preview.isEmpty ? "Text" : preview
        }
    }

    public var symbolName: String {
        switch self {
        case .empty:
            return "doc.on.clipboard"
        case .files:
            return "doc.fill"
        case .image:
            return "photo.fill"
        case .webURL:
            return "link"
        case .text:
            return "text.alignleft"
        }
    }
}
