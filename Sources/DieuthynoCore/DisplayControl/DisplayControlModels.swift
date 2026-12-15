import Foundation

/// Standard MCCS / DDC/CI Virtual Control Panel (VCP) feature codes.
public enum DDCVCPCode: UInt8, CaseIterable, Codable, Hashable, Sendable {
    case brightness = 0x10
    case contrast = 0x12
    case audioVolume = 0x62
    case audioMute = 0x8D
}

/// Decoded response from a DDC/CI Get VCP Feature reply packet.
public struct DDCReadReply: Equatable, Sendable {
    public let vcpCode: UInt8
    public let currentValue: UInt16
    public let maxValue: UInt16

    public init(vcpCode: UInt8, currentValue: UInt16, maxValue: UInt16) {
        self.vcpCode = vcpCode
        self.currentValue = currentValue
        self.maxValue = maxValue
    }

    /// Normalized 0.0...1.0 fraction (`currentValue / maxValue`).
    public var normalizedFraction: Double {
        guard maxValue > 0 else { return 0 }
        return min(max(Double(currentValue) / Double(maxValue), 0), 1)
    }
}

/// Pure Swift DDC/CI wire-protocol packet builder and parser.
public enum DDCProtocol {
    public static let chipAddress: UInt8 = 0x37
    public static let dataAddress: UInt8 = 0x51
    public static let writeAddressByte: UInt8 = 0x6E // 0x37 << 1
    public static let readAddressByte: UInt8 = 0x6F  // (0x37 << 1) | 1
    public static let replySourceAddress: UInt8 = 0x50

    /// Builds a 6-byte DDC/CI Set VCP Feature payload (sent to `chipAddress` 0x37, sub-address `0x51`):
    /// `[0x84, 0x03, vcpCode, valueHigh, valueLow, checksum]`
    public static func buildWritePacket(vcpCode: UInt8, value: UInt16) -> [UInt8] {
        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcpCode, high, low]
        let checksum = computeChecksum(seed: writeAddressByte ^ dataAddress, bytes: packet)
        packet.append(checksum)
        return packet
    }

    /// Builds a 4-byte DDC/CI Get VCP Feature request payload (sent to `chipAddress` 0x37, sub-address `0x51`):
    /// `[0x82, 0x01, vcpCode, checksum]`
    public static func buildReadRequestPacket(vcpCode: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, vcpCode]
        let checksum = computeChecksum(seed: writeAddressByte ^ dataAddress, bytes: packet)
        packet.append(checksum)
        return packet
    }

    /// Parses either an 11-byte or 12-byte DDC/CI Get VCP Feature Reply packet.
    ///
    /// Standard 12-byte layout (IOAVService / full DDC reply):
    /// `[0x6E, 0x88, 0x02, resultCode, vcpCode, vcpType, maxHi, maxLo, curHi, curLo, checksum, ...]`
    /// Standard 11-byte layout (starts at `0x6E`, bytes `0...10`):
    /// `bytes[0] = 0x6E`, `bytes[1] = 0x88`, `bytes[2] = 0x02`, `bytes[3] = 0x00` (no error),
    /// `bytes[4] = vcpCode`, `bytes[6..7] = maxValue`, `bytes[8..9] = currentValue`, `bytes[10] = checksum`.
    /// Also supports 10-byte stripped layout starting directly at length byte `0x88` (`bytes[0] == 0x88`).
    public static func parseReadReply(_ bytes: [UInt8], expectedVCPCode: UInt8) -> DDCReadReply? {
        if bytes.count >= 11, bytes[0] == writeAddressByte, bytes[1] == 0x88 {
            let expectedChecksum = computeChecksum(seed: replySourceAddress, bytes: Array(bytes[0..<10]))
            guard bytes[10] == expectedChecksum else { return nil }
            guard bytes[2] == 0x02, bytes[3] == 0x00, bytes[4] == expectedVCPCode else { return nil }
            let maxVal = (UInt16(bytes[6]) << 8) | UInt16(bytes[7])
            let curVal = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])
            return DDCReadReply(vcpCode: expectedVCPCode, currentValue: curVal, maxValue: maxVal)
        }

        if bytes.count >= 10, bytes[0] == 0x88 {
            let expectedChecksum = computeChecksum(seed: replySourceAddress ^ writeAddressByte, bytes: Array(bytes[0..<9]))
            guard bytes[9] == expectedChecksum else { return nil }
            guard bytes[1] == 0x02, bytes[2] == 0x00, bytes[3] == expectedVCPCode else { return nil }
            let maxVal = (UInt16(bytes[5]) << 8) | UInt16(bytes[6])
            let curVal = (UInt16(bytes[7]) << 8) | UInt16(bytes[8])
            return DDCReadReply(vcpCode: expectedVCPCode, currentValue: curVal, maxValue: maxVal)
        }

        return nil
    }

    public static func computeChecksum(seed: UInt8, bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed) { $0 ^ $1 }
    }
}

/// How an external display's brightness is currently controlled.
public enum DisplayControlMode: String, Codable, Equatable, Sendable {
    case ddcHardware
    case softwareGamma
    case unavailable

    public var badgeLabel: String {
        switch self {
        case .ddcHardware:   return "DDC/CI"
        case .softwareGamma: return "Software"
        case .unavailable:   return "Read-only"
        }
    }
}

/// Persisted display level preferences keyed by a display's stable vendor/model/serial identifier.
public struct SavedDisplayProfile: Equatable, Codable, Sendable {
    public var brightness: Double
    public var contrast: Double
    public var volume: Double
    public var isMuted: Bool

    public init(
        brightness: Double = 0.75,
        contrast: Double = 0.75,
        volume: Double = 0.5,
        isMuted: Bool = false
    ) {
        self.brightness = min(max(brightness, 0), 1)
        self.contrast = min(max(contrast, 0), 1)
        self.volume = min(max(volume, 0), 1)
        self.isMuted = isMuted
    }
}

/// Live state of a connected external display.
public struct ExternalDisplayState: Identifiable, Equatable, Codable, Sendable {
    public let id: UInt32
    public let profileKey: String
    public let name: String
    public let vendorNumber: UInt32
    public let modelNumber: UInt32
    public let serialNumber: UInt32
    public var supportsDDC: Bool
    public var supportsAudioVolume: Bool
    public var controlMode: DisplayControlMode
    public var brightness: Double
    public var contrast: Double
    public var volume: Double
    public var isMuted: Bool
    public var maxBrightnessRaw: UInt16
    public var maxContrastRaw: UInt16
    public var maxVolumeRaw: UInt16

    public init(
        id: UInt32,
        profileKey: String,
        name: String,
        vendorNumber: UInt32 = 0,
        modelNumber: UInt32 = 0,
        serialNumber: UInt32 = 0,
        supportsDDC: Bool = false,
        supportsAudioVolume: Bool = false,
        controlMode: DisplayControlMode = .softwareGamma,
        brightness: Double = 0.75,
        contrast: Double = 0.75,
        volume: Double = 0.5,
        isMuted: Bool = false,
        maxBrightnessRaw: UInt16 = 100,
        maxContrastRaw: UInt16 = 100,
        maxVolumeRaw: UInt16 = 100
    ) {
        self.id = id
        self.profileKey = profileKey
        self.name = name
        self.vendorNumber = vendorNumber
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.supportsDDC = supportsDDC
        self.supportsAudioVolume = supportsAudioVolume
        self.controlMode = controlMode
        self.brightness = min(max(brightness, 0), 1)
        self.contrast = min(max(contrast, 0), 1)
        self.volume = min(max(volume, 0), 1)
        self.isMuted = isMuted
        self.maxBrightnessRaw = max(1, maxBrightnessRaw)
        self.maxContrastRaw = max(1, maxContrastRaw)
        self.maxVolumeRaw = max(1, maxVolumeRaw)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UInt32.self, forKey: .id)
        self.profileKey = try container.decode(String.self, forKey: .profileKey)
        self.name = try container.decode(String.self, forKey: .name)
        self.vendorNumber = try container.decodeIfPresent(UInt32.self, forKey: .vendorNumber) ?? 0
        self.modelNumber = try container.decodeIfPresent(UInt32.self, forKey: .modelNumber) ?? 0
        self.serialNumber = try container.decodeIfPresent(UInt32.self, forKey: .serialNumber) ?? 0
        self.supportsDDC = try container.decodeIfPresent(Bool.self, forKey: .supportsDDC) ?? false
        self.supportsAudioVolume = try container.decodeIfPresent(Bool.self, forKey: .supportsAudioVolume) ?? false
        self.controlMode = try container.decodeIfPresent(DisplayControlMode.self, forKey: .controlMode) ?? .softwareGamma
        self.brightness = min(max(try container.decodeIfPresent(Double.self, forKey: .brightness) ?? 0.75, 0), 1)
        self.contrast = min(max(try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.75, 0), 1)
        self.volume = min(max(try container.decodeIfPresent(Double.self, forKey: .volume) ?? 0.5, 0), 1)
        self.isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.maxBrightnessRaw = max(1, try container.decodeIfPresent(UInt16.self, forKey: .maxBrightnessRaw) ?? 100)
        self.maxContrastRaw = max(1, try container.decodeIfPresent(UInt16.self, forKey: .maxContrastRaw) ?? 100)
        self.maxVolumeRaw = max(1, try container.decodeIfPresent(UInt16.self, forKey: .maxVolumeRaw) ?? 100)
    }

    public static func makeProfileKey(
        vendor: UInt32,
        model: UInt32,
        serial: UInt32,
        name: String,
        location: String? = nil
    ) -> String {
        if serial != 0 {
            return "\(vendor)-\(model)-\(serial)"
        }
        if let location, !location.isEmpty {
            return "\(vendor)-\(model)-\(location)"
        }
        return "\(vendor)-\(model)-\(name.lowercased())"
    }
}
