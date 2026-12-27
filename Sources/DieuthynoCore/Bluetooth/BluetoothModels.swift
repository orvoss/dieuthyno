import Foundation

/// High-level device category inferred from device name and Bluetooth Class of Device (CoD).
public enum BluetoothDeviceCategory: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case airPods
    case airPodsPro
    case airPodsMax
    case headphones
    case speaker
    case keyboard
    case mouse
    case trackpad
    case gamepad
    case phone
    case computer
    case watch
    case other

    public var displayName: String {
        switch self {
        case .airPods: return "AirPods"
        case .airPodsPro: return "AirPods Pro"
        case .airPodsMax: return "AirPods Max"
        case .headphones: return "Headphones"
        case .speaker: return "Speaker"
        case .keyboard: return "Keyboard"
        case .mouse: return "Mouse"
        case .trackpad: return "Trackpad"
        case .gamepad: return "Controller"
        case .phone: return "Phone"
        case .computer: return "Computer"
        case .watch: return "Watch"
        case .other: return "Bluetooth Device"
        }
    }

    /// Universally available macOS 14+ SF Symbol name for this device category.
    public var symbolName: String {
        switch self {
        case .airPods:
            return "airpods"
        case .airPodsPro:
            return "airpodspro"
        case .airPodsMax:
            return "airpodsmax"
        case .headphones:
            return "headphones"
        case .speaker:
            return "hifispeaker.fill"
        case .keyboard:
            return "keyboard"
        case .mouse:
            return "computermouse.fill"
        case .trackpad:
            return "hand.point.up.left.fill"
        case .gamepad:
            return "gamecontroller.fill"
        case .phone:
            return "iphone"
        case .computer:
            return "laptopcomputer"
        case .watch:
            return "applewatch"
        case .other:
            return "wave.3.right"
        }
    }

    public var isAudioDevice: Bool {
        switch self {
        case .airPods, .airPodsPro, .airPodsMax, .headphones, .speaker:
            return true
        default:
            return false
        }
    }

    /// Infers the most accurate device category from the advertised name and Bluetooth SIG Class of Device fields.
    public static func classify(name: String, majorClass: UInt32, minorClass: UInt32) -> BluetoothDeviceCategory {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Apple & well-known product heuristics first because CoD is often generic.
        if lower.contains("airpods max") {
            return .airPodsMax
        }
        if lower.contains("airpods pro") {
            return .airPodsPro
        }
        if lower.contains("airpods") {
            return .airPods
        }
        if lower.contains("trackpad") {
            return .trackpad
        }
        if lower.contains("keyboard") || lower.contains("keychron") || lower.contains("hhkb") {
            return .keyboard
        }
        if lower.contains("mouse") || lower.contains("mx master") || lower.contains("mx anywhere") || lower.contains("mx vertical") {
            return .mouse
        }
        if lower.contains("dualsense") || lower.contains("dualshock") || lower.contains("xbox") || lower.contains("gamepad") || lower.contains("controller") {
            return .gamepad
        }
        if lower.contains("speaker") || lower.contains("homepod") || lower.contains("soundlink") || lower.contains("jbl ") || lower.contains("sonos") {
            return .speaker
        }
        if lower.contains("beats") || lower.contains("headphone") || lower.contains("earbud") || lower.contains("buds") || lower.contains("wh-1000") || lower.contains("wf-1000") || lower.contains("quietcomfort") || lower.contains("qc45") || lower.contains("qc35") {
            return .headphones
        }
        if lower.contains("watch") {
            return .watch
        }
        if lower.contains("iphone") || lower.contains("pixel") || lower.contains("galaxy s") {
            return .phone
        }
        if lower.contains("macbook") || lower.contains("imac") || lower.contains("mac mini") || lower.contains("mac studio") || lower.contains("mac pro") {
            return .computer
        }

        // Bluetooth SIG Assigned Numbers (Major / Minor Device Class).
        switch majorClass {
        case 0x01: // Computer
            return .computer
        case 0x02: // Phone
            return .phone
        case 0x04: // Audio / Video
            switch minorClass {
            case 0x05, 0x08, 0x09, 0x0A: // Loudspeaker, Car audio, Set-top box, HiFi audio
                return .speaker
            default:
                return .headphones
            }
        case 0x05: // Peripheral (HID)
            let pointingKeyboardBits = minorClass & 0x30
            let lowerSubtype = minorClass & 0x0F
            if lowerSubtype == 0x01 || lowerSubtype == 0x02 { // Joystick / Gamepad
                return .gamepad
            }
            if pointingKeyboardBits == 0x20 { // Pointing device
                return .mouse
            }
            if pointingKeyboardBits == 0x10 || pointingKeyboardBits == 0x30 { // Keyboard / Combo
                return .keyboard
            }
            return .other
        case 0x07: // Wearable
            return .watch
        default:
            return .other
        }
    }
}

/// Battery telemetry reported for a Bluetooth device (single battery or AirPods left/right/case).
public struct BluetoothBatteryInfo: Equatable, Hashable, Codable, Sendable {
    public var singlePercent: Int?
    public var leftPercent: Int?
    public var rightPercent: Int?
    public var casePercent: Int?

    public init(
        singlePercent: Int? = nil,
        leftPercent: Int? = nil,
        rightPercent: Int? = nil,
        casePercent: Int? = nil
    ) {
        self.singlePercent = Self.sanitizePercent(singlePercent, allowZero: true)
        self.leftPercent = Self.sanitizePercent(leftPercent, allowZero: false)
        self.rightPercent = Self.sanitizePercent(rightPercent, allowZero: false)
        self.casePercent = Self.sanitizePercent(casePercent, allowZero: false)
    }

    /// True if at least one valid battery percentage is present.
    public var hasAnyReading: Bool {
        singlePercent != nil || leftPercent != nil || rightPercent != nil || casePercent != nil
    }

    /// True when separate left/right earbud percentages are available.
    public var isMultiPart: Bool {
        leftPercent != nil || rightPercent != nil
    }

    /// Representative percentage used for sorting, low-battery warnings, and compact menu bar display.
    /// For multi-part earbuds, uses the lower of left/right so low charge is surfaced immediately.
    public var primaryPercent: Int? {
        if let left = leftPercent, let right = rightPercent {
            return min(left, right)
        }
        if let single = singlePercent {
            return single
        }
        return leftPercent ?? rightPercent ?? casePercent
    }

    public func isLow(threshold: Int = 20) -> Bool {
        guard let percent = primaryPercent else { return false }
        return percent <= threshold
    }

    /// Compact inline breakdown for device rows (e.g. `"85%"` or `"L 90% · R 85% · Case 60%"`).
    public var compactSummary: String? {
        if isMultiPart {
            var parts: [String] = []
            if let left = leftPercent {
                parts.append("L \(left)%")
            }
            if let right = rightPercent {
                parts.append("R \(right)%")
            }
            if let caseVal = casePercent {
                parts.append("Case \(caseVal)%")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        if let single = singlePercent {
            return "\(single)%"
        }
        if let caseVal = casePercent {
            return "Case \(caseVal)%"
        }
        return nil
    }

    /// Short percentage string for menu bar badges (e.g. `"85%"`).
    public var shortMenuBarText: String? {
        primaryPercent.map { "\($0)%" }
    }

    public var batterySymbolName: String {
        guard let percent = primaryPercent else {
            return "battery.50percent"
        }
        switch percent {
        case 88...100:
            return "battery.100percent"
        case 63..<88:
            return "battery.75percent"
        case 38..<63:
            return "battery.50percent"
        case 13..<38:
            return "battery.25percent"
        default:
            return "battery.0percent"
        }
    }

    public static func sanitizePercent(_ raw: Int?, allowZero: Bool) -> Int? {
        guard let raw else { return nil }
        let lowerBound = allowZero ? 0 : 1
        guard raw >= lowerBound, raw <= 100 else { return nil }
        return raw
    }
}

/// Snapshot of a single paired or connected Bluetooth device.
public struct BluetoothDeviceInfo: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { address }
    public var address: String
    public var name: String
    public var category: BluetoothDeviceCategory
    public var isConnected: Bool
    public var isPaired: Bool
    public var isFavorite: Bool
    public var rssi: Int?
    public var battery: BluetoothBatteryInfo?
    public var majorClass: UInt32
    public var minorClass: UInt32

    public init(
        address: String,
        name: String,
        category: BluetoothDeviceCategory? = nil,
        isConnected: Bool,
        isPaired: Bool = true,
        isFavorite: Bool = false,
        rssi: Int? = nil,
        battery: BluetoothBatteryInfo? = nil,
        majorClass: UInt32 = 0,
        minorClass: UInt32 = 0
    ) {
        let normalizedAddress = BluetoothDevicePolicy.normalizeAddress(address)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? normalizedAddress.uppercased() : trimmedName
        self.address = normalizedAddress
        self.name = displayName
        self.category = category ?? BluetoothDeviceCategory.classify(
            name: displayName,
            majorClass: majorClass,
            minorClass: minorClass
        )
        self.isConnected = isConnected
        self.isPaired = isPaired
        self.isFavorite = isFavorite
        self.rssi = rssi
        self.battery = (battery?.hasAnyReading == true) ? battery : nil
        self.majorClass = majorClass
        self.minorClass = minorClass
    }
}

/// Menu bar display style when Bluetooth is pinned directly to the macOS menu bar.
public enum BluetoothMenuBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case iconOnly
    case connectedCount
    case batteryPercent
    case deviceAndBattery

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly:
            return "Icon Only"
        case .connectedCount:
            return "Connected Device Count"
        case .batteryPercent:
            return "Primary Device Battery"
        case .deviceAndBattery:
            return "Device Name & Battery"
        }
    }
}

/// macOS TCC Bluetooth authorization state.
public enum BluetoothAuthorizationState: String, Codable, Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
    case restricted

    public var needsUserPermissionSettings: Bool {
        self == .denied || self == .restricted
    }

    public var displayLabel: String {
        switch self {
        case .notDetermined:
            return "Not Requested"
        case .allowed:
            return "Allowed"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        }
    }
}

/// Persistent user configuration for the Bluetooth utility.
public struct BluetoothConfiguration: Codable, Equatable, Sendable {
    public static let minLowBatteryThreshold = 5
    public static let maxLowBatteryThreshold = 50
    public static let defaultLowBatteryThreshold = 20
    public static let supportedLowBatteryThresholds: [Int] = [10, 15, 20, 25, 30]

    public var isEnabled: Bool
    public var menuBarStyle: BluetoothMenuBarStyle
    public var showDisconnectedDevices: Bool
    public var lowBatteryWarningThreshold: Int {
        didSet { lowBatteryWarningThreshold = Self.clampLowBatteryThreshold(lowBatteryWarningThreshold) }
    }
    public var pinnedDeviceAddress: String? {
        didSet { pinnedDeviceAddress = Self.normalizedOptionalAddress(pinnedDeviceAddress) }
    }
    public var togglePowerShortcut: GlobalHotkey?
    public var openDirectActionTogglesPower: Bool

    public init(
        isEnabled: Bool = true,
        menuBarStyle: BluetoothMenuBarStyle = .iconOnly,
        showDisconnectedDevices: Bool = true,
        lowBatteryWarningThreshold: Int = defaultLowBatteryThreshold,
        pinnedDeviceAddress: String? = nil,
        togglePowerShortcut: GlobalHotkey? = nil,
        openDirectActionTogglesPower: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.menuBarStyle = menuBarStyle
        self.showDisconnectedDevices = showDisconnectedDevices
        self.lowBatteryWarningThreshold = Self.clampLowBatteryThreshold(lowBatteryWarningThreshold)
        self.pinnedDeviceAddress = Self.normalizedOptionalAddress(pinnedDeviceAddress)
        self.togglePowerShortcut = togglePowerShortcut
        self.openDirectActionTogglesPower = openDirectActionTogglesPower
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true

        if let rawStyle = try? container.decodeIfPresent(String.self, forKey: .menuBarStyle),
           let parsedStyle = BluetoothMenuBarStyle(rawValue: rawStyle)
        {
            self.menuBarStyle = parsedStyle
        } else {
            self.menuBarStyle = .iconOnly
        }

        self.showDisconnectedDevices = try container.decodeIfPresent(Bool.self, forKey: .showDisconnectedDevices) ?? true

        let rawThreshold = try container.decodeIfPresent(Int.self, forKey: .lowBatteryWarningThreshold)
            ?? Self.defaultLowBatteryThreshold
        self.lowBatteryWarningThreshold = Self.clampLowBatteryThreshold(rawThreshold)

        let rawPinned = try container.decodeIfPresent(String.self, forKey: .pinnedDeviceAddress)
        self.pinnedDeviceAddress = Self.normalizedOptionalAddress(rawPinned)

        self.togglePowerShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .togglePowerShortcut)
        self.openDirectActionTogglesPower = try container.decodeIfPresent(Bool.self, forKey: .openDirectActionTogglesPower) ?? false
    }

    public static func clampLowBatteryThreshold(_ value: Int) -> Int {
        min(max(value, minLowBatteryThreshold), maxLowBatteryThreshold)
    }

    public static func normalizedOptionalAddress(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        return BluetoothDevicePolicy.normalizeAddress(raw)
    }
}

/// Complete immutable snapshot of the host Bluetooth controller and paired devices.
public struct BluetoothSnapshot: Equatable, Sendable {
    public static let empty = BluetoothSnapshot(
        isHardwareAvailable: true,
        isPoweredOn: false,
        authorization: .notDetermined,
        controllerAddress: nil,
        devices: [],
        lastUpdatedAt: nil
    )

    public var isHardwareAvailable: Bool
    public var isPoweredOn: Bool
    public var authorization: BluetoothAuthorizationState
    public var controllerAddress: String?
    public var devices: [BluetoothDeviceInfo]
    public var lastUpdatedAt: Date?

    public init(
        isHardwareAvailable: Bool = true,
        isPoweredOn: Bool = false,
        authorization: BluetoothAuthorizationState = .notDetermined,
        controllerAddress: String? = nil,
        devices: [BluetoothDeviceInfo] = [],
        lastUpdatedAt: Date? = nil
    ) {
        self.isHardwareAvailable = isHardwareAvailable
        self.isPoweredOn = isPoweredOn
        self.authorization = authorization
        self.controllerAddress = controllerAddress
        self.devices = devices
        self.lastUpdatedAt = lastUpdatedAt
    }

    /// Ignores `lastUpdatedAt`, which changes on every fetch and would make every refresh look like a change.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isHardwareAvailable == rhs.isHardwareAvailable
            && lhs.isPoweredOn == rhs.isPoweredOn
            && lhs.authorization == rhs.authorization
            && lhs.controllerAddress == rhs.controllerAddress
            && lhs.devices == rhs.devices
    }

    public var connectedDevices: [BluetoothDeviceInfo] {
        devices.filter(\.isConnected)
    }

    public var disconnectedDevices: [BluetoothDeviceInfo] {
        devices.filter { !$0.isConnected }
    }

    public var connectedCount: Int {
        connectedDevices.count
    }
}
