import Foundation

/// Pure deterministic sorting, address normalization, battery merging, plist cache parsing,
/// and status/menu bar formatting for Bluetooth devices.
public enum BluetoothDevicePolicy {
    /// Normalizes a Bluetooth MAC address to lowercase colon-separated format (`aa:bb:cc:dd:ee:ff`)
    /// so `IOBluetoothDevice`, IORegistry (`aa-bb-cc-dd-ee-ff`), and plist keys always match.
    public static func normalizeAddress(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hexOnly = trimmed.filter { $0.isHexDigit }
        guard hexOnly.count == 12 else {
            return trimmed.replacingOccurrences(of: "-", with: ":")
        }
        var pairs: [String] = []
        pairs.reserveCapacity(6)
        var index = hexOnly.startIndex
        for _ in 0..<6 {
            let next = hexOnly.index(index, offsetBy: 2)
            pairs.append(String(hexOnly[index..<next]))
            index = next
        }
        return pairs.joined(separator: ":")
    }

    /// Merges battery readings from `IOBluetoothDevice` properties, IORegistry HID entries,
    /// and `/Library/Preferences/com.apple.Bluetooth.plist` `DeviceCache` into a single reading.
    public static func mergeBatteryReadings(
        ioBluetoothBattery: BluetoothBatteryInfo?,
        ioRegistryByAddress: [String: Int],
        ioRegistryByProductName: [String: Int],
        plistCacheByAddress: [String: BluetoothBatteryInfo],
        deviceAddress: String,
        deviceName: String
    ) -> BluetoothBatteryInfo? {
        let normalizedAddress = normalizeAddress(deviceAddress)
        let normalizedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let plistBattery = plistCacheByAddress[normalizedAddress]
        let hidPercent = ioRegistryByAddress[normalizedAddress]
            ?? (normalizedName.isEmpty ? nil : ioRegistryByProductName[normalizedName])

        let left = ioBluetoothBattery?.leftPercent ?? plistBattery?.leftPercent
        let right = ioBluetoothBattery?.rightPercent ?? plistBattery?.rightPercent
        let caseVal = ioBluetoothBattery?.casePercent ?? plistBattery?.casePercent
        let single = ioBluetoothBattery?.singlePercent
            ?? BluetoothBatteryInfo.sanitizePercent(hidPercent, allowZero: true)
            ?? plistBattery?.singlePercent

        let merged = BluetoothBatteryInfo(
            singlePercent: single,
            leftPercent: left,
            rightPercent: right,
            casePercent: caseVal
        )
        return merged.hasAnyReading ? merged : nil
    }

    /// Parses `/Library/Preferences/com.apple.Bluetooth.plist` `DeviceCache` battery percentages.
    public static func parseBluetoothPlistCache(data: Data) -> [String: BluetoothBatteryInfo] {
        guard let root = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any],
              let deviceCache = root["DeviceCache"] as? [String: [String: Any]]
        else {
            return [:]
        }

        var result: [String: BluetoothBatteryInfo] = [:]
        for (rawAddress, attributes) in deviceCache {
            let address = normalizeAddress(rawAddress)
            guard !address.isEmpty else { continue }

            let single = intValue(attributes["BatteryPercent"])
                ?? intValue(attributes["BatteryPercentSingle"])
                ?? intValue(attributes["BatteryPercentCombined"])
            let left = intValue(attributes["BatteryPercentLeft"])
            let right = intValue(attributes["BatteryPercentRight"])
            let caseVal = intValue(attributes["BatteryPercentCase"])

            let info = BluetoothBatteryInfo(
                singlePercent: single,
                leftPercent: left,
                rightPercent: right,
                casePercent: caseVal
            )
            if info.hasAnyReading {
                result[address] = info
            }
        }
        return result
    }

    /// Sorts paired devices: connected first, then pinned/favorite, then audio/battery devices,
    /// then alphabetically by name.
    public static func sortDevices(
        _ devices: [BluetoothDeviceInfo],
        pinnedAddress: String? = nil
    ) -> [BluetoothDeviceInfo] {
        let normalizedPin = pinnedAddress.map(normalizeAddress)
        return devices.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected {
                return lhs.isConnected && !rhs.isConnected
            }
            if let normalizedPin {
                let lhsPinned = lhs.address == normalizedPin
                let rhsPinned = rhs.address == normalizedPin
                if lhsPinned != rhsPinned {
                    return lhsPinned && !rhsPinned
                }
            }
            if lhs.isFavorite != rhs.isFavorite {
                return lhs.isFavorite && !rhs.isFavorite
            }
            if lhs.isConnected && lhs.category.isAudioDevice != rhs.category.isAudioDevice {
                return lhs.category.isAudioDevice && !rhs.category.isAudioDevice
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.address < rhs.address
        }
    }

    /// Chooses the best connected device to display battery for in the menu bar.
    /// Prefers the user's pinned device if connected with a battery reading; otherwise picks
    /// the connected device with the lowest battery percentage (preferring audio devices on ties).
    public static func selectMenuBarBatteryDevice(
        from devices: [BluetoothDeviceInfo],
        preferredAddress: String?
    ) -> BluetoothDeviceInfo? {
        let connectedWithBattery = devices.filter { $0.isConnected && $0.battery?.primaryPercent != nil }
        guard !connectedWithBattery.isEmpty else { return nil }

        if let preferredAddress {
            let normalized = normalizeAddress(preferredAddress)
            if let preferred = connectedWithBattery.first(where: { $0.address == normalized }) {
                return preferred
            }
        }

        return connectedWithBattery.min { lhs, rhs in
            let lhsPct = lhs.battery?.primaryPercent ?? 101
            let rhsPct = rhs.battery?.primaryPercent ?? 101
            if lhsPct != rhsPct {
                return lhsPct < rhsPct
            }
            if lhs.category.isAudioDevice != rhs.category.isAudioDevice {
                return lhs.category.isAudioDevice && !rhs.category.isAudioDevice
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Formats optional text shown next to the Bluetooth icon when pinned to the macOS menu bar.
    public static func formatMenuBarTitle(
        snapshot: BluetoothSnapshot,
        configuration: BluetoothConfiguration
    ) -> String? {
        guard configuration.isEnabled else { return nil }
        if snapshot.authorization.needsUserPermissionSettings || !snapshot.isHardwareAvailable {
            return nil
        }

        switch configuration.menuBarStyle {
        case .iconOnly:
            return nil
        case .connectedCount:
            guard snapshot.isPoweredOn else { return "Off" }
            let count = snapshot.connectedCount
            return count > 0 ? "\(count)" : nil
        case .batteryPercent:
            guard snapshot.isPoweredOn else { return "Off" }
            return selectMenuBarBatteryDevice(
                from: snapshot.devices,
                preferredAddress: configuration.pinnedDeviceAddress
            )?.battery?.shortMenuBarText
        case .deviceAndBattery:
            guard snapshot.isPoweredOn else { return "Off" }
            guard let device = selectMenuBarBatteryDevice(
                from: snapshot.devices,
                preferredAddress: configuration.pinnedDeviceAddress
            ), let batteryText = device.battery?.shortMenuBarText else {
                let count = snapshot.connectedCount
                return count > 0 ? "\(count)" : nil
            }
            let shortName = compactDeviceName(device.name, maxLength: 14)
            return "\(shortName) \(batteryText)"
        }
    }

    /// Concise status line for popover header, settings, and BoringNotchBridge.
    public static func formatStatusLine(
        snapshot: BluetoothSnapshot,
        isEnabled: Bool
    ) -> String {
        guard isEnabled else {
            return "Bluetooth utility off"
        }
        if snapshot.authorization.needsUserPermissionSettings {
            return "Bluetooth access required"
        }
        if !snapshot.isHardwareAvailable {
            return "Bluetooth unavailable"
        }
        if !snapshot.isPoweredOn {
            return "Bluetooth Off"
        }
        let connected = snapshot.connectedDevices
        if connected.isEmpty {
            return "On · No devices connected"
        }
        if connected.count == 1, let only = connected.first {
            if let pct = only.battery?.shortMenuBarText {
                return "\(only.name) · \(pct)"
            }
            return "\(only.name) connected"
        }
        return "On · \(connected.count) connected"
    }

    /// Trims long Bluetooth device names cleanly for compact menu bar display.
    public static func compactDeviceName(_ name: String, maxLength: Int) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength, maxLength > 2 else {
            return trimmed
        }
        return String(trimmed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int {
            return intVal
        }
        if let number = raw as? NSNumber {
            return number.intValue
        }
        return nil
    }
}
