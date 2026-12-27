import Foundation

// MARK: - USB-IF Vendor Lookup

/// Curated lookup table of common USB-IF Vendor IDs for cables, e-marker silicon, chargers, and docks.
public enum USBPDVendorDatabase {
    private static let namesByID: [Int: String] = [
        0x03F0: "HP",
        0x043E: "LG",
        0x0451: "Texas Instruments",
        0x046D: "Logitech",
        0x04B4: "Infineon / Cypress",
        0x04E8: "Samsung",
        0x050D: "Belkin",
        0x054C: "Sony",
        0x05AC: "Apple",
        0x0781: "SanDisk",
        0x090C: "Silicon Motion",
        0x0951: "Kingston",
        0x0B05: "ASUS",
        0x0BDA: "Realtek",
        0x0CF3: "Qualcomm",
        0x0FD9: "Elgato",
        0x1058: "Western Digital",
        0x12D1: "Huawei",
        0x14B0: "StarTech",
        0x1532: "Razer",
        0x17EF: "Lenovo",
        0x18D1: "Google",
        0x1D03: "Sonnet",
        0x1DA0: "Parade Technologies",
        0x1E91: "OWC",
        0x2109: "VIA Labs",
        0x2188: "CalDigit",
        0x2230: "Plugable",
        0x2299: "Satechi",
        0x2717: "Xiaomi",
        0x291A: "Anker",
        0x2B24: "Cable Matters",
        0x2B89: "UGREEN",
        0x2C7C: "Quectel",
        0x2E7E: "Hynetek",
        0x2F16: "Shenzhen Kejinming",
        0x311C: "Southchip",
        0x3293: "Baseus",
        0x413C: "Dell",
        0x8086: "Intel",
        0x8087: "Intel"
    ]

    public static func vendorName(for vendorID: Int) -> String? {
        guard vendorID > 0 else { return nil }
        return namesByID[vendorID]
    }

    public static func formattedHexID(_ id: Int) -> String {
        String(format: "0x%04X", id & 0xFFFF)
    }
}

// MARK: - USB-PD VDO Models & Decoder (USB Power Delivery Rev 3.1 / 3.2)

/// UFP / SOP' product type from ID Header VDO bits 29..27 (USB-PD Table 6.34).
public enum USBPDUFPProductType: Int, Codable, Equatable, Hashable, Sendable {
    case undefined = 0
    case pdusbHub = 1
    case pdusbPeripheral = 2
    case passiveCable = 3
    case activeCable = 4
    case alternateModeAdapter = 5
    case vconnPoweredDevice = 6
    case other = 7

    public var isCable: Bool {
        self == .passiveCable || self == .activeCable
    }

    public var displayName: String {
        switch self {
        case .undefined: return "Unspecified"
        case .pdusbHub: return "USB Hub"
        case .pdusbPeripheral: return "USB Peripheral"
        case .passiveCable: return "Passive Cable"
        case .activeCable: return "Active Cable"
        case .alternateModeAdapter: return "Alt-Mode Adapter"
        case .vconnPoweredDevice: return "VCONN-Powered Device"
        case .other: return "Other"
        }
    }
}

/// DFP product type from ID Header VDO bits 25..23 (USB-PD Table 6.34).
public enum USBPDDFPProductType: Int, Codable, Equatable, Hashable, Sendable {
    case undefined = 0
    case pdusbHub = 1
    case host = 2
    case powerBrick = 3
    case reserved4 = 4
    case reserved5 = 5
    case reserved6 = 6
    case reserved7 = 7

    public var displayName: String {
        switch self {
        case .undefined: return "Unspecified"
        case .pdusbHub: return "USB Hub"
        case .host: return "Host"
        case .powerBrick: return "Power Adapter"
        case .reserved4, .reserved5, .reserved6, .reserved7:
            return "Unspecified"
        }
    }
}

/// Decoded USB-PD ID Header VDO (VDO[0]).
public struct USBPDIDHeader: Codable, Equatable, Hashable, Sendable {
    public let usbCommHost: Bool
    public let usbCommDevice: Bool
    public let modalOperation: Bool
    public let ufpProductType: USBPDUFPProductType
    public let dfpProductType: USBPDDFPProductType
    public let vendorID: Int

    public var isCable: Bool {
        ufpProductType.isCable
    }

    public var isVCONNPoweredDevice: Bool {
        ufpProductType == .vconnPoweredDevice
    }

    public init(
        usbCommHost: Bool,
        usbCommDevice: Bool,
        modalOperation: Bool,
        ufpProductType: USBPDUFPProductType,
        dfpProductType: USBPDDFPProductType,
        vendorID: Int
    ) {
        self.usbCommHost = usbCommHost
        self.usbCommDevice = usbCommDevice
        self.modalOperation = modalOperation
        self.ufpProductType = ufpProductType
        self.dfpProductType = dfpProductType
        self.vendorID = vendorID
    }
}

/// Cable data speed encoding from Cable VDO bits 2..0 (USB-PD Table 6.42 / 6.43).
public enum USBCableSpeedRating: Int, Codable, Equatable, Hashable, Sendable {
    case usb20 = 0
    case usb32Gen1 = 1
    case usb32Gen2 = 2
    case usb4Gen3 = 3
    case usb4Gen4 = 4

    public var maxGbps: Double {
        switch self {
        case .usb20: return 0.48
        case .usb32Gen1: return 5.0
        case .usb32Gen2: return 10.0
        case .usb4Gen3: return 40.0
        case .usb4Gen4: return 80.0
        }
    }

    public var shortLabel: String {
        switch self {
        case .usb20: return "USB 2.0 · 480 Mbps"
        case .usb32Gen1: return "USB 3.2 · 5 Gbps"
        case .usb32Gen2: return "USB 3.2 · 10 Gbps"
        case .usb4Gen3: return "USB4 · 40 Gbps"
        case .usb4Gen4: return "USB4 · 80 Gbps"
        }
    }

    public var compactBadge: String {
        switch self {
        case .usb20: return "480M"
        case .usb32Gen1: return "5G"
        case .usb32Gen2: return "10G"
        case .usb4Gen3: return "40G"
        case .usb4Gen4: return "80G"
        }
    }

    public var detailedLabel: String {
        switch self {
        case .usb20: return "USB 2.0 (480 Mbps)"
        case .usb32Gen1: return "USB 3.2 Gen 1 (5 Gbps)"
        case .usb32Gen2: return "USB 3.2 Gen 2 (10 Gbps)"
        case .usb4Gen3: return "USB4 Gen 3 / TB4 (40 Gbps)"
        case .usb4Gen4: return "USB4 Gen 4 / TB5 (80 Gbps)"
        }
    }
}

/// Cable VBUS current handling capability from Cable VDO bits 6..5.
public enum USBCableCurrentRating: Int, Codable, Equatable, Hashable, Sendable {
    case usbDefault = 0
    case threeAmp = 1
    case fiveAmp = 2

    public var maxAmps: Double {
        switch self {
        case .usbDefault, .threeAmp:
            return 3.0
        case .fiveAmp:
            return 5.0
        }
    }

    public var label: String {
        switch self {
        case .usbDefault: return "3A (Default)"
        case .threeAmp: return "3A"
        case .fiveAmp: return "5A"
        }
    }

    public var compactLabel: String {
        switch self {
        case .usbDefault, .threeAmp: return "3A"
        case .fiveAmp: return "5A"
        }
    }
}

/// Cable plug type from Cable VDO bits 19..18.
public enum USBCablePlugType: Int, Codable, Equatable, Hashable, Sendable {
    case typeA = 0
    case typeB = 1
    case typeC = 2
    case captive = 3

    public var label: String {
        switch self {
        case .typeA: return "USB-A Plug"
        case .typeB: return "USB-B Plug"
        case .typeC: return "USB-C Plug"
        case .captive: return "Captive Cable"
        }
    }
}

public enum USBCableConstructionType: String, Codable, Equatable, Hashable, Sendable {
    case passive
    case active
    case optical
    case unmarked

    public var label: String {
        switch self {
        case .passive: return "Passive"
        case .active: return "Active"
        case .optical: return "Optical"
        case .unmarked: return "Unmarked"
        }
    }
}

/// Spec compliance / trust anomaly flagged while validating e-marker VDO fields.
public enum USBCableTrustWarning: Codable, Equatable, Hashable, Sendable {
    case unregisteredVendorID
    case reservedSpeedEncoding(Int)
    case reservedCurrentEncoding(Int)
    case reservedLatencyEncoding(Int)
    case invalidVDOVersion(Int)
    case invalidCableTermination(Int)
    case eprClaimedWithLowMaxVoltage
    case activeLayoutBitOnPassiveCable

    public var summary: String {
        switch self {
        case .unregisteredVendorID:
            return "Vendor ID is 0x0000 (not registered with USB-IF)."
        case .reservedSpeedEncoding(let raw):
            return "Speed field uses reserved USB-PD encoding (\(raw))."
        case .reservedCurrentEncoding(let raw):
            return "Current rating uses reserved USB-PD encoding (\(raw))."
        case .reservedLatencyEncoding(let raw):
            return "Cable latency field uses a reserved value (\(raw))."
        case .invalidVDOVersion(let raw):
            return "Cable VDO version (\(raw)) is invalid for this cable type."
        case .invalidCableTermination(let raw):
            return "Cable termination encoding (\(raw)) conflicts with passive/active type."
        case .eprClaimedWithLowMaxVoltage:
            return "Claims EPR support (240W) while reporting only 20V max VBUS."
        case .activeLayoutBitOnPassiveCable:
            return "Passive cable sets an active-only SOP'' controller bit."
        }
    }
}

/// Decoded Passive or Active Cable VDO1 (VDO[3]).
public struct USBCableVDO: Codable, Equatable, Hashable, Sendable {
    public let speed: USBCableSpeedRating
    public let current: USBCableCurrentRating
    public let maxVoltageVolts: Int
    public let maxWatts: Int
    public let isActive: Bool
    public let eprCapable: Bool
    public let plugType: USBCablePlugType
    public let vbusThroughCable: Bool
    public let latencyNanoseconds: Int?
    public let vdoVersionRaw: Int
    public let cableTerminationRaw: Int
    public let latencyRaw: Int
    public let sopDoubleControllerPresent: Bool
    public let warnings: [USBCableTrustWarning]

    public init(
        speed: USBCableSpeedRating,
        current: USBCableCurrentRating,
        maxVoltageVolts: Int,
        maxWatts: Int,
        isActive: Bool,
        eprCapable: Bool,
        plugType: USBCablePlugType,
        vbusThroughCable: Bool,
        latencyNanoseconds: Int?,
        vdoVersionRaw: Int,
        cableTerminationRaw: Int,
        latencyRaw: Int,
        sopDoubleControllerPresent: Bool,
        warnings: [USBCableTrustWarning]
    ) {
        self.speed = speed
        self.current = current
        self.maxVoltageVolts = maxVoltageVolts
        self.maxWatts = maxWatts
        self.isActive = isActive
        self.eprCapable = eprCapable
        self.plugType = plugType
        self.vbusThroughCable = vbusThroughCable
        self.latencyNanoseconds = latencyNanoseconds
        self.vdoVersionRaw = vdoVersionRaw
        self.cableTerminationRaw = cableTerminationRaw
        self.latencyRaw = latencyRaw
        self.sopDoubleControllerPresent = sopDoubleControllerPresent
        self.warnings = warnings
    }
}

/// Decoded Active Cable VDO2 (VDO[4] on active cables, USB-PD Table 6.44).
public struct USBCableActiveVDO2: Codable, Equatable, Hashable, Sendable {
    public let maxOperatingTempC: Int
    public let shutdownTempC: Int
    public let isOptical: Bool
    public let isRetimer: Bool
    public let usb4Supported: Bool
    public let usb32Supported: Bool
    public let usb2Supported: Bool
    public let twoLanesSupported: Bool
    public let usb4AsymmetricMode: Bool
    public let usbGen2OrHigher: Bool

    public init(
        maxOperatingTempC: Int,
        shutdownTempC: Int,
        isOptical: Bool,
        isRetimer: Bool,
        usb4Supported: Bool,
        usb32Supported: Bool,
        usb2Supported: Bool,
        twoLanesSupported: Bool,
        usb4AsymmetricMode: Bool,
        usbGen2OrHigher: Bool
    ) {
        self.maxOperatingTempC = maxOperatingTempC
        self.shutdownTempC = shutdownTempC
        self.isOptical = isOptical
        self.isRetimer = isRetimer
        self.usb4Supported = usb4Supported
        self.usb32Supported = usb32Supported
        self.usb2Supported = usb2Supported
        self.twoLanesSupported = twoLanesSupported
        self.usb4AsymmetricMode = usb4AsymmetricMode
        self.usbGen2OrHigher = usbGen2OrHigher
    }
}

/// Pure USB-PD Rev 3.1 / 3.2 VDO bitfield decoder.
public enum USBPDCableVDODecoder {
    /// Decodes a 4-byte little-endian IOKit `Data` blob into a `UInt32` VDO word.
    public static func decodeVDO(fromLittleEndianData data: Data) -> UInt32? {
        guard data.count >= 4 else { return nil }
        return UInt32(data[data.startIndex])
            | (UInt32(data[data.startIndex + 1]) << 8)
            | (UInt32(data[data.startIndex + 2]) << 16)
            | (UInt32(data[data.startIndex + 3]) << 24)
    }

    public static func decodeIDHeader(_ word: UInt32) -> USBPDIDHeader {
        let usbHost = ((word >> 31) & 1) == 1
        let usbDevice = ((word >> 30) & 1) == 1
        let ufpRaw = Int((word >> 27) & 0b111)
        let modal = ((word >> 26) & 1) == 1
        let dfpRaw = Int((word >> 23) & 0b111)
        let vendorID = Int(word & 0xFFFF)

        return USBPDIDHeader(
            usbCommHost: usbHost,
            usbCommDevice: usbDevice,
            modalOperation: modal,
            ufpProductType: USBPDUFPProductType(rawValue: ufpRaw) ?? .undefined,
            dfpProductType: USBPDDFPProductType(rawValue: dfpRaw) ?? .undefined,
            vendorID: vendorID
        )
    }

    public static func decodeCableVDO(_ word: UInt32, isActive: Bool) -> USBCableVDO {
        let speedRaw = Int(word & 0b111)
        let decodedSpeed = USBCableSpeedRating(rawValue: speedRaw)
        let speed = decodedSpeed ?? .usb20

        let sopDoublePresent = ((word >> 3) & 1) == 1
        let vbusThrough = isActive && (((word >> 4) & 1) == 1)

        let currentRaw = Int((word >> 5) & 0b11)
        let decodedCurrent = USBCableCurrentRating(rawValue: currentRaw)
        let current = decodedCurrent ?? .usbDefault

        let maxVoltageRaw = Int((word >> 9) & 0b11)
        let terminationRaw = Int((word >> 11) & 0b11)
        let latencyRaw = Int((word >> 13) & 0b1111)
        let eprCapable = ((word >> 17) & 1) == 1
        let plugRaw = Int((word >> 18) & 0b11)
        let plugType = USBCablePlugType(rawValue: plugRaw) ?? .typeC
        let vdoVersionRaw = Int((word >> 21) & 0b111)

        var warnings: [USBCableTrustWarning] = []
        if decodedSpeed == nil {
            warnings.append(.reservedSpeedEncoding(speedRaw))
        }
        if decodedCurrent == nil {
            warnings.append(.reservedCurrentEncoding(currentRaw))
        }

        let latencyInvalid: Bool
        if latencyRaw == 0 {
            latencyInvalid = true
        } else if isActive {
            latencyInvalid = latencyRaw >= 0b1011
        } else {
            latencyInvalid = latencyRaw >= 0b1001
        }
        if latencyInvalid {
            warnings.append(.reservedLatencyEncoding(latencyRaw))
        }

        let vdoVersionInvalid: Bool
        if isActive {
            vdoVersionInvalid = !(vdoVersionRaw == 0 || vdoVersionRaw == 0b010 || vdoVersionRaw == 0b011)
        } else {
            vdoVersionInvalid = vdoVersionRaw != 0
        }
        if vdoVersionInvalid {
            warnings.append(.invalidVDOVersion(vdoVersionRaw))
        }

        let terminationInvalid = isActive ? (terminationRaw < 0b10) : (terminationRaw >= 0b10)
        if terminationInvalid {
            warnings.append(.invalidCableTermination(terminationRaw))
        }

        if !isActive && eprCapable && maxVoltageRaw != 3 {
            warnings.append(.eprClaimedWithLowMaxVoltage)
        }

        if !isActive && sopDoublePresent {
            warnings.append(.activeLayoutBitOnPassiveCable)
        }

        // Per USB-PD Table 6.42: encoding 3 = 50V insulation rating (48V max deliverable EPR);
        // encodings 0, 1, 2 map to 20V SPR.
        let maxVoltageVolts = (maxVoltageRaw == 3) ? 50 : 20
        let deliverableVolts = min(Double(maxVoltageVolts), 48.0)
        let maxWatts = Int((deliverableVolts * current.maxAmps).rounded())

        let latencyNs: Int?
        switch latencyRaw {
        case 0b0001: latencyNs = 10
        case 0b0010: latencyNs = 20
        case 0b0011: latencyNs = 30
        case 0b0100: latencyNs = 40
        case 0b0101: latencyNs = 50
        case 0b0110: latencyNs = 60
        case 0b0111: latencyNs = 70
        case 0b1000: latencyNs = 80
        case 0b1001 where isActive: latencyNs = 1000
        case 0b1010 where isActive: latencyNs = 2000
        default: latencyNs = nil
        }

        return USBCableVDO(
            speed: speed,
            current: current,
            maxVoltageVolts: maxVoltageVolts,
            maxWatts: maxWatts,
            isActive: isActive,
            eprCapable: eprCapable,
            plugType: plugType,
            vbusThroughCable: vbusThrough,
            latencyNanoseconds: latencyNs,
            vdoVersionRaw: vdoVersionRaw,
            cableTerminationRaw: terminationRaw,
            latencyRaw: latencyRaw,
            sopDoubleControllerPresent: sopDoublePresent,
            warnings: warnings
        )
    }

    public static func decodeActiveCableVDO2(_ word: UInt32) -> USBCableActiveVDO2 {
        let maxOperatingTemp = Int((word >> 24) & 0xFF)
        let shutdownTemp = Int((word >> 16) & 0xFF)
        let isOptical = ((word >> 10) & 1) == 1
        let isRetimer = ((word >> 9) & 1) == 1

        // Note: per USB-PD Table 6.44, USB4/USB3.2/USB2.0 supported bits are inverted (0 = supported, 1 = not supported).
        let usb4Supported = ((word >> 8) & 1) == 0
        let usb2Supported = ((word >> 5) & 1) == 0
        let usb32Supported = ((word >> 4) & 1) == 0
        let twoLanesSupported = ((word >> 3) & 1) == 1
        let usb4AsymmetricMode = ((word >> 1) & 1) == 1
        let usbGen2OrHigher = (word & 1) == 1

        return USBCableActiveVDO2(
            maxOperatingTempC: maxOperatingTemp,
            shutdownTempC: shutdownTemp,
            isOptical: isOptical,
            isRetimer: isRetimer,
            usb4Supported: usb4Supported,
            usb32Supported: usb32Supported,
            usb2Supported: usb2Supported,
            twoLanesSupported: twoLanesSupported,
            usb4AsymmetricMode: usb4AsymmetricMode,
            usbGen2OrHigher: usbGen2OrHigher
        )
    }
}

// MARK: - Port, Cable, Power & Transport Models

public enum USBCablePortKind: String, Codable, Equatable, Hashable, Sendable {
    case usbC
    case magSafe

    public var label: String {
        switch self {
        case .usbC: return "USB-C"
        case .magSafe: return "MagSafe"
        }
    }

    public var symbolName: String {
        switch self {
        case .usbC: return "cable.connector"
        case .magSafe: return "bolt.horizontal.fill"
        }
    }
}

/// Decoded e-marker identity read from SOP' / SOP'' or MagSafe StateCC.
public struct USBCableIdentity: Codable, Equatable, Hashable, Sendable {
    public let vendorID: Int
    public let productID: Int
    public let bcdDevice: Int
    public let specRevision: Int
    public let certXID: UInt32
    public let idHeader: USBPDIDHeader?
    public let cableVDO: USBCableVDO?
    public let activeVDO2: USBCableActiveVDO2?
    public let rawVDOs: [UInt32]

    public var vendorName: String? {
        let effectiveVID = vendorID != 0 ? vendorID : (idHeader?.vendorID ?? 0)
        return USBPDVendorDatabase.vendorName(for: effectiveVID)
    }

    public var effectiveVendorID: Int {
        vendorID != 0 ? vendorID : (idHeader?.vendorID ?? 0)
    }

    public var isUSBIFCertified: Bool {
        certXID != 0
    }

    public var trustWarnings: [USBCableTrustWarning] {
        var result = cableVDO?.warnings ?? []
        if !rawVDOs.isEmpty && effectiveVendorID == 0 {
            result.insert(.unregisteredVendorID, at: 0)
        }
        return result
    }

    public init(
        vendorID: Int,
        productID: Int,
        bcdDevice: Int = 0,
        specRevision: Int = 0,
        certXID: UInt32 = 0,
        idHeader: USBPDIDHeader? = nil,
        cableVDO: USBCableVDO? = nil,
        activeVDO2: USBCableActiveVDO2? = nil,
        rawVDOs: [UInt32] = []
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.bcdDevice = bcdDevice
        self.specRevision = specRevision
        self.certXID = certXID
        self.idHeader = idHeader
        self.cableVDO = cableVDO
        self.activeVDO2 = activeVDO2
        self.rawVDOs = rawVDOs
    }

    /// Convenience factory that decodes a raw VDO array read from IOKit SOP' metadata.
    public static func from(
        vendorID: Int,
        productID: Int,
        bcdDevice: Int = 0,
        specRevision: Int = 0,
        rawVDOs: [UInt32]
    ) -> USBCableIdentity {
        let header = rawVDOs.first.map { USBPDCableVDODecoder.decodeIDHeader($0) }
        let certXID: UInt32 = rawVDOs.count > 1 ? rawVDOs[1] : 0

        let cableVDO: USBCableVDO?
        let activeVDO2: USBCableActiveVDO2?
        if let header, header.isCable, rawVDOs.count > 3 {
            let isActive = header.ufpProductType == .activeCable
            cableVDO = USBPDCableVDODecoder.decodeCableVDO(rawVDOs[3], isActive: isActive)
            if isActive && rawVDOs.count > 4 {
                activeVDO2 = USBPDCableVDODecoder.decodeActiveCableVDO2(rawVDOs[4])
            } else {
                activeVDO2 = nil
            }
        } else {
            cableVDO = nil
            activeVDO2 = nil
        }

        return USBCableIdentity(
            vendorID: vendorID,
            productID: productID,
            bcdDevice: bcdDevice,
            specRevision: specRevision,
            certXID: certXID,
            idHeader: header,
            cableVDO: cableVDO,
            activeVDO2: activeVDO2,
            rawVDOs: rawVDOs
        )
    }
}

/// Port partner (connected device or power adapter) identity from SOP Discover Identity.
public struct USBCablePartnerIdentity: Codable, Equatable, Hashable, Sendable {
    public let vendorID: Int
    public let productID: Int
    public let specRevision: Int
    public let idHeader: USBPDIDHeader?

    public var vendorName: String? {
        let effectiveVID = vendorID != 0 ? vendorID : (idHeader?.vendorID ?? 0)
        return USBPDVendorDatabase.vendorName(for: effectiveVID)
    }

    public var roleLabel: String? {
        // Reserved codes have no role of their own, so they must not hide the UFP one.
        if let dfp = idHeader?.dfpProductType, [.pdusbHub, .host, .powerBrick].contains(dfp) {
            return dfp.displayName
        }
        if let ufp = idHeader?.ufpProductType, ufp != .undefined {
            return ufp.displayName
        }
        return nil
    }

    public init(
        vendorID: Int,
        productID: Int,
        specRevision: Int = 0,
        idHeader: USBPDIDHeader? = nil
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.specRevision = specRevision
        self.idHeader = idHeader
    }
}

/// A USB-PD Power Data Object (PDO) or negotiated contract.
public struct USBPDPowerProfile: Codable, Equatable, Hashable, Sendable {
    public let voltageMillivolts: Int
    public let maxCurrentMilliamps: Int
    public let maxPowerMilliwatts: Int
    public let isFixedSupply: Bool

    public var voltageVolts: Double {
        Double(voltageMillivolts) / 1000.0
    }

    public var maxCurrentAmps: Double {
        Double(maxCurrentMilliamps) / 1000.0
    }

    public var maxPowerWatts: Double {
        if maxPowerMilliwatts > 0 {
            return Double(maxPowerMilliwatts) / 1000.0
        }
        return voltageVolts * maxCurrentAmps
    }

    public var roundedWatts: Int {
        Int(maxPowerWatts.rounded())
    }

    public var voltageShortLabel: String {
        let v = voltageVolts
        if abs(v - v.rounded()) < 0.05 {
            return "\(Int(v.rounded()))V"
        }
        return String(format: "%.1fV", v)
    }

    public var compactLabel: String {
        let currentStr: String
        let a = maxCurrentAmps
        if abs(a - a.rounded()) < 0.05 {
            currentStr = "\(Int(a.rounded()))A"
        } else {
            currentStr = String(format: "%.2fA", a)
        }
        return "\(voltageShortLabel) × \(currentStr) (\(roundedWatts)W)"
    }

    public init(
        voltageMillivolts: Int,
        maxCurrentMilliamps: Int,
        maxPowerMilliwatts: Int? = nil,
        isFixedSupply: Bool = true
    ) {
        self.voltageMillivolts = max(0, voltageMillivolts)
        self.maxCurrentMilliamps = max(0, maxCurrentMilliamps)
        if let maxPowerMilliwatts, maxPowerMilliwatts > 0 {
            self.maxPowerMilliwatts = maxPowerMilliwatts
        } else {
            self.maxPowerMilliwatts = max(0, (voltageMillivolts * maxCurrentMilliamps) / 1000)
        }
        self.isFixedSupply = isFixedSupply
    }
}

public enum USBCablePowerMeterSource: String, Codable, Equatable, Hashable, Sendable {
    case smcPortChannel
    case smcSystemDCIn
    case batteryTelemetry
    case negotiatedContract

    public var displayName: String {
        switch self {
        case .smcPortChannel: return "SMC Port Sensor"
        case .smcSystemDCIn: return "SMC DC-In Sensor"
        case .batteryTelemetry: return "Battery Telemetry"
        case .negotiatedContract: return "PD Contract"
        }
    }
}

/// Real-time measured power on a port or system input rail.
public struct USBCableLivePower: Codable, Equatable, Hashable, Sendable {
    public let watts: Double
    public let voltageVolts: Double?
    public let currentAmps: Double?
    public let source: USBCablePowerMeterSource

    public init(
        watts: Double,
        voltageVolts: Double? = nil,
        currentAmps: Double? = nil,
        source: USBCablePowerMeterSource
    ) {
        self.watts = watts
        self.voltageVolts = voltageVolts
        self.currentAmps = currentAmps
        self.source = source
    }
}

/// Active DisplayPort Alternate Mode or tunneled DP link information.
public struct USBCableDisplayInfo: Codable, Equatable, Hashable, Sendable {
    public let monitorName: String?
    public let manufacturerName: String?
    public let laneCount: Int?
    public let maxLaneCount: Int?
    public let linkRateDescription: String?
    public let isTunneled: Bool

    public var displayTitle: String {
        if let name = monitorName, !name.isEmpty {
            return name
        }
        if let mfr = manufacturerName, !mfr.isEmpty {
            return "\(mfr) Display"
        }
        return "External Display"
    }

    public var linkSummary: String {
        var parts: [String] = []
        if let lanes = laneCount, lanes > 0 {
            parts.append("\(lanes) lane\(lanes == 1 ? "" : "s")")
        }
        if let rate = linkRateDescription, !rate.isEmpty {
            parts.append(rate)
        }
        if isTunneled {
            parts.append("Tunneled")
        }
        return parts.isEmpty ? "DisplayPort Active" : parts.joined(separator: " · ")
    }

    public init(
        monitorName: String? = nil,
        manufacturerName: String? = nil,
        laneCount: Int? = nil,
        maxLaneCount: Int? = nil,
        linkRateDescription: String? = nil,
        isTunneled: Bool = false
    ) {
        self.monitorName = monitorName
        self.manufacturerName = manufacturerName
        self.laneCount = laneCount
        self.maxLaneCount = maxLaneCount
        self.linkRateDescription = linkRateDescription
        self.isTunneled = isTunneled
    }
}

/// Active data & display transports running over a physical USB-C port.
public struct USBCableTransportInfo: Codable, Equatable, Hashable, Sendable {
    public let activeTransports: [String]
    public let usb3SignalingDescription: String?
    public let usb3MaxGbps: Double?
    public let usbDataRole: String?
    public let cioCableGeneration: Int?
    public let cioLinkSpeedGbps: Double?
    public let cioAsymmetricMode: Bool?
    public let displayPort: USBCableDisplayInfo?

    public var hasThunderboltOrUSB4: Bool {
        activeTransports.contains("CIO") || activeTransports.contains("USB4") || cioLinkSpeedGbps != nil
    }

    public var hasUSB3: Bool {
        activeTransports.contains("USB3") || usb3MaxGbps != nil
    }

    public var hasUSB2Only: Bool {
        activeTransports.contains("USB2") && !hasUSB3 && !hasThunderboltOrUSB4
    }

    public init(
        activeTransports: [String] = [],
        usb3SignalingDescription: String? = nil,
        usb3MaxGbps: Double? = nil,
        usbDataRole: String? = nil,
        cioCableGeneration: Int? = nil,
        cioLinkSpeedGbps: Double? = nil,
        cioAsymmetricMode: Bool? = nil,
        displayPort: USBCableDisplayInfo? = nil
    ) {
        self.activeTransports = activeTransports
        self.usb3SignalingDescription = usb3SignalingDescription
        self.usb3MaxGbps = usb3MaxGbps
        self.usbDataRole = usbDataRole
        self.cioCableGeneration = cioCableGeneration
        self.cioLinkSpeedGbps = cioLinkSpeedGbps
        self.cioAsymmetricMode = cioAsymmetricMode
        self.displayPort = displayPort
    }
}

/// Complete state of one physical USB-C or MagSafe port on the Mac.
public struct USBCablePortInfo: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let serviceName: String
    public let displayName: String
    public let portKind: USBCablePortKind
    public let portNumber: Int
    public let isConnected: Bool
    public let plugOrientation: Int?
    public let controllerActiveCable: Bool?
    public let controllerOpticalCable: Bool?
    public let cableIdentity: USBCableIdentity?
    public let partnerIdentity: USBCablePartnerIdentity?
    public let negotiatedPower: USBPDPowerProfile?
    public let offeredProfiles: [USBPDPowerProfile]
    public let livePower: USBCableLivePower?
    public let transport: USBCableTransportInfo
    public let connectedDeviceNames: [String]
    public let overcurrentCount: Int
    public let connectionCount: Int?
    public let plugEventCount: Int?
    public let firmwareVersion: String?
    public let ldcmState: String?

    public var constructionType: USBCableConstructionType {
        if controllerOpticalCable == true || cableIdentity?.activeVDO2?.isOptical == true {
            return .optical
        }
        if controllerActiveCable == true || cableIdentity?.cableVDO?.isActive == true {
            return .active
        }
        if cableIdentity?.cableVDO != nil {
            return .passive
        }
        return .unmarked
    }

    public var isLiquidDetected: Bool {
        guard let state = ldcmState?.trimmingCharacters(in: .whitespacesAndNewlines), !state.isEmpty else {
            return false
        }
        let lower = state.lowercased()
        return lower != "idle" && lower != "dry" && lower != "clear" && lower != "disabled"
    }

    public var isChargingInput: Bool {
        guard isConnected else { return false }
        if let negotiated = negotiatedPower, negotiated.maxPowerWatts > 0 {
            return true
        }
        if let live = livePower, live.watts >= 1.0 {
            return true
        }
        return false
    }

    public var orientationLabel: String? {
        switch plugOrientation {
        case 1: return "CC1"
        case 2: return "CC2"
        default: return nil
        }
    }

    public init(
        id: String,
        serviceName: String,
        displayName: String,
        portKind: USBCablePortKind,
        portNumber: Int,
        isConnected: Bool,
        plugOrientation: Int? = nil,
        controllerActiveCable: Bool? = nil,
        controllerOpticalCable: Bool? = nil,
        cableIdentity: USBCableIdentity? = nil,
        partnerIdentity: USBCablePartnerIdentity? = nil,
        negotiatedPower: USBPDPowerProfile? = nil,
        offeredProfiles: [USBPDPowerProfile] = [],
        livePower: USBCableLivePower? = nil,
        transport: USBCableTransportInfo = USBCableTransportInfo(),
        connectedDeviceNames: [String] = [],
        overcurrentCount: Int = 0,
        connectionCount: Int? = nil,
        plugEventCount: Int? = nil,
        firmwareVersion: String? = nil,
        ldcmState: String? = nil
    ) {
        self.id = id
        self.serviceName = serviceName
        self.displayName = displayName
        self.portKind = portKind
        self.portNumber = portNumber
        self.isConnected = isConnected
        self.plugOrientation = plugOrientation
        self.controllerActiveCable = controllerActiveCable
        self.controllerOpticalCable = controllerOpticalCable
        self.cableIdentity = cableIdentity
        self.partnerIdentity = partnerIdentity
        self.negotiatedPower = negotiatedPower
        self.offeredProfiles = offeredProfiles
        self.livePower = livePower
        self.transport = transport
        self.connectedDeviceNames = connectedDeviceNames
        self.overcurrentCount = overcurrentCount
        self.connectionCount = connectionCount
        self.plugEventCount = plugEventCount
        self.firmwareVersion = firmwareVersion
        self.ldcmState = ldcmState
    }
}

/// System-wide power input & battery context from SMC and `AppleSmartBattery`.
public struct USBCableSystemPowerSummary: Codable, Equatable, Hashable, Sendable {
    public let hasBattery: Bool
    public let chargePercent: Int?
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let dcInWatts: Double?
    public let dcInVolts: Double?
    public let dcInAmps: Double?
    public let dcInSource: USBCablePowerMeterSource?
    public let batteryWatts: Double?
    public let adapterRatedWatts: Int?
    public let adapterVoltageMV: Int?
    public let adapterCurrentMA: Int?
    public let adapterName: String?
    public let adapterManufacturer: String?
    public let smcAvailable: Bool

    public static let empty = USBCableSystemPowerSummary(
        hasBattery: false,
        chargePercent: nil,
        isPluggedIn: false,
        isCharging: false,
        dcInWatts: nil,
        dcInVolts: nil,
        dcInAmps: nil,
        dcInSource: nil,
        batteryWatts: nil,
        adapterRatedWatts: nil,
        adapterVoltageMV: nil,
        adapterCurrentMA: nil,
        adapterName: nil,
        adapterManufacturer: nil,
        smcAvailable: false
    )

    public init(
        hasBattery: Bool,
        chargePercent: Int? = nil,
        isPluggedIn: Bool,
        isCharging: Bool,
        dcInWatts: Double? = nil,
        dcInVolts: Double? = nil,
        dcInAmps: Double? = nil,
        dcInSource: USBCablePowerMeterSource? = nil,
        batteryWatts: Double? = nil,
        adapterRatedWatts: Int? = nil,
        adapterVoltageMV: Int? = nil,
        adapterCurrentMA: Int? = nil,
        adapterName: String? = nil,
        adapterManufacturer: String? = nil,
        smcAvailable: Bool = false
    ) {
        self.hasBattery = hasBattery
        self.chargePercent = chargePercent
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.dcInWatts = dcInWatts
        self.dcInVolts = dcInVolts
        self.dcInAmps = dcInAmps
        self.dcInSource = dcInSource
        self.batteryWatts = batteryWatts
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterVoltageMV = adapterVoltageMV
        self.adapterCurrentMA = adapterCurrentMA
        self.adapterName = adapterName
        self.adapterManufacturer = adapterManufacturer
        self.smcAvailable = smcAvailable
    }
}

/// Complete point-in-time snapshot of all USB-C / MagSafe ports and power metering.
public struct USBCableSnapshot: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let isAppleSilicon: Bool
    public let ports: [USBCablePortInfo]
    public let systemPower: USBCableSystemPowerSummary

    public var connectedPorts: [USBCablePortInfo] {
        ports.filter(\.isConnected)
    }

    public var activeChargingPort: USBCablePortInfo? {
        guard systemPower.isPluggedIn else { return nil }
        let charging = connectedPorts.filter(\.isChargingInput)
        return charging.max { lhs, rhs in
            let lw = lhs.livePower?.watts ?? lhs.negotiatedPower?.maxPowerWatts ?? 0
            let rw = rhs.livePower?.watts ?? rhs.negotiatedPower?.maxPowerWatts ?? 0
            return lw < rw
        }
    }

    public var primaryLivePowerWatts: Double? {
        guard systemPower.isPluggedIn else { return nil }
        if let dcIn = systemPower.dcInWatts, dcIn > 0.2 {
            return dcIn
        }
        if let portPower = activeChargingPort?.livePower?.watts, portPower > 0.2 {
            return portPower
        }
        if let negotiated = activeChargingPort?.negotiatedPower?.maxPowerWatts, negotiated > 0 {
            return negotiated
        }
        if let rated = systemPower.adapterRatedWatts, rated > 0 {
            return Double(rated)
        }
        return nil
    }

    public init(
        timestamp: Date = Date(),
        isAppleSilicon: Bool,
        ports: [USBCablePortInfo],
        systemPower: USBCableSystemPowerSummary
    ) {
        self.timestamp = timestamp
        self.isAppleSilicon = isAppleSilicon
        self.ports = ports
        self.systemPower = systemPower
    }
}
