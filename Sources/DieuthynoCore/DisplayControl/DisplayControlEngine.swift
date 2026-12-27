import Foundation

/// Pure Swift display brightness curve, software gamma scaling, media-key step math,
/// built-in display sync, and DDC/CI write debouncing logic.
public enum DisplayControlEngine {
    /// Converts a normalized 0.0...1.0 value into a raw VCP integer in `0...maxRaw`.
    public static func rawVCPValue(
        fromNormalized normalized: Double,
        maxRaw: UInt16,
        usePerceptualCurve: Bool = false
    ) -> UInt16 {
        let clamped = min(max(normalized.isFinite ? normalized : 0, 0), 1)
        let curved = usePerceptualCurve ? pow(clamped, 1.35) : clamped
        let scaled = (curved * Double(maxRaw)).rounded()
        return UInt16(min(max(scaled, 0), Double(maxRaw)))
    }

    /// Converts a raw VCP integer back into a normalized 0.0...1.0 value.
    public static func normalizedValue(
        fromRaw raw: UInt16,
        maxRaw: UInt16,
        usePerceptualCurve: Bool = false
    ) -> Double {
        guard maxRaw > 0 else { return 0 }
        let ratio = min(max(Double(raw) / Double(maxRaw), 0), 1)
        if usePerceptualCurve {
            return pow(ratio, 1.0 / 1.35)
        }
        return ratio
    }

    /// Maps normalized brightness (0.0...1.0) into a safe gamma multiplier (`minimumFloor...1.0`)
    /// so software dimming never blacks out a monitor completely.
    public static func softwareGammaScale(
        forNormalizedBrightness brightness: Double,
        minimumFloor: Double = 0.15
    ) -> Double {
        let floorClamped = min(max(minimumFloor, 0.05), 0.5)
        let b = min(max(brightness.isFinite ? brightness : 1, 0), 1)
        return floorClamped + b * (1.0 - floorClamped)
    }

    /// Adjusts a normalized 0.0...1.0 brightness or volume level by one media-key step.
    /// When `fineStep` is `true` (macOS Option+Shift modifier), uses a quarter step.
    public static func adjustedLevel(
        current: Double,
        stepPercent: Int,
        increasing: Bool,
        fineStep: Bool = false
    ) -> Double {
        let baseStep = Double(DisplayControlConfiguration.clampStep(stepPercent)) / 100.0
        let step = fineStep ? (baseStep / 4.0) : baseStep
        let delta = increasing ? step : -step
        let next = (current.isFinite ? current : 0) + delta
        return min(max(next, 0), 1)
    }

    /// Computes a new external display brightness synced to built-in MacBook display changes.
    /// Applies relative deltas once an initial baseline is known, or matches built-in directly initially.
    public static func syncedExternalBrightness(
        builtInBrightness: Double,
        previousBuiltIn: Double?,
        currentExternal: Double
    ) -> Double {
        let targetBuiltIn = min(max(builtInBrightness, 0), 1)
        guard let previousBuiltIn else {
            return targetBuiltIn
        }
        let delta = targetBuiltIn - min(max(previousBuiltIn, 0), 1)
        return min(max(currentExternal + delta, 0), 1)
    }

    /// Determines whether a DDC/CI display genuinely exposes audio speaker volume control.
    /// Requires a valid VCP `0x62` (Audio Speaker Volume) reply with a non-zero maximum range.
    public static func supportsAudioVolume(volumeReply: DDCReadReply?) -> Bool {
        guard let volumeReply else { return false }
        return volumeReply.maxValue > 0
    }

    /// Decodes MCCS VCP `0x8D` (Audio Mute) reply: `1` = muted, `2` = unmuted.
    /// The volume to keep after a probe. Muting writes 0 to the hardware, so a zero reading from a
    /// muted display is not the level to restore on unmute.
    public static func probedVolume(reading: Double, saved: Double, isMuted: Bool) -> Double {
        isMuted && reading <= 0.005 ? saved : reading
    }

    public static func isMuted(fromAudioMuteReply muteReply: DDCReadReply?) -> Bool? {
        guard let muteReply else { return nil }
        switch muteReply.currentValue {
        case 1: return true
        case 2: return false
        default: return nil
        }
    }

    /// Returns `true` when raising or dragging volume while muted should also send MCCS `audioMute = 2`.
    public static func shouldUnmuteOnVolumeChange(wasMuted: Bool, newVolume: Double) -> Bool {
        wasMuted && newVolume.isFinite && newVolume > 0.005
    }

    /// Extracts the 32-bit little-endian serial number from raw EDID bytes `12...15`, if non-zero.
    public static func extractSerialNumber(fromEDID edid: Data) -> UInt32? {
        guard edid.count >= 16 else { return nil }
        let start = edid.startIndex
        let b0 = UInt32(edid[start + 12])
        let b1 = UInt32(edid[start + 13]) << 8
        let b2 = UInt32(edid[start + 14]) << 16
        let b3 = UInt32(edid[start + 15]) << 24
        let serial = b0 | b1 | b2 | b3
        return serial == 0 ? nil : serial
    }

    /// Matches external displays to discovered hardware DDC/CI endpoints using the strongest
    /// available identity signals first (EDID, registry path/location, vendor+model+serial,
    /// vendor+model+name, vendor+model) with deterministic port-ordered fallback.
    public static func matchHardwareServices(
        displays: [DDCDisplayIdentity],
        services: [DDCHardwareServiceDescriptor]
    ) -> [UInt32: Int] {
        guard !displays.isEmpty, !services.isEmpty else { return [:] }

        let orderedDisplays = displays.sorted { lhs, rhs in
            if lhs.unitNumber != rhs.unitNumber {
                return lhs.unitNumber < rhs.unitNumber
            }
            return lhs.displayID < rhs.displayID
        }
        let orderedServices = services.sorted { lhs, rhs in
            let lPath = lhs.registryPath ?? ""
            let rPath = rhs.registryPath ?? ""
            if lPath != rPath {
                return lPath < rPath
            }
            return lhs.index < rhs.index
        }

        var usedServiceIndices: Set<Int> = []
        var mapping: [UInt32: Int] = [:]

        func assign(_ display: DDCDisplayIdentity, _ service: DDCHardwareServiceDescriptor) {
            usedServiceIndices.insert(service.index)
            mapping[display.displayID] = service.index
        }

        // Pass 1: Exact raw EDID match (uniquely distinguishes identical-model panels).
        for display in orderedDisplays where mapping[display.displayID] == nil {
            guard let edid = display.edid, !edid.isEmpty else { continue }
            if let match = orderedServices.first(where: { service in
                !usedServiceIndices.contains(service.index)
                    && service.edid == edid
            }) {
                assign(display, match)
            }
        }

        // Pass 2: Registry path / IODisplayLocation match.
        for display in orderedDisplays where mapping[display.displayID] == nil {
            guard let location = display.location, !location.isEmpty else { continue }
            if let match = orderedServices.first(where: { service in
                guard !usedServiceIndices.contains(service.index),
                      let path = service.registryPath, !path.isEmpty
                else { return false }
                return locationsMatch(location, path)
            }) {
                assign(display, match)
            }
        }

        // Pass 3: Exact vendor + model + non-zero serial number.
        for display in orderedDisplays where mapping[display.displayID] == nil {
            guard display.serialNumber != 0 else { continue }
            if let match = orderedServices.first(where: { service in
                !usedServiceIndices.contains(service.index)
                    && service.vendorNumber == display.vendorNumber
                    && service.modelNumber == display.modelNumber
                    && service.serialNumber == display.serialNumber
            }) {
                assign(display, match)
            }
        }

        // Pass 4: Exact vendor + model + product name.
        for display in orderedDisplays where mapping[display.displayID] == nil {
            guard !display.name.isEmpty else { continue }
            if let match = orderedServices.first(where: { service in
                guard !usedServiceIndices.contains(service.index),
                      service.vendorNumber == display.vendorNumber,
                      service.modelNumber == display.modelNumber,
                      let productName = service.productName, !productName.isEmpty
                else { return false }
                return productName.caseInsensitiveCompare(display.name) == .orderedSame
            }) {
                assign(display, match)
            }
        }

        // Pass 5: Exact vendor + model (paired deterministically by unitNumber <-> registryPath).
        for display in orderedDisplays where mapping[display.displayID] == nil {
            if let match = orderedServices.first(where: { service in
                !usedServiceIndices.contains(service.index)
                    && service.vendorNumber == display.vendorNumber
                    && service.modelNumber == display.modelNumber
            }) {
                assign(display, match)
            }
        }

        // Pass 6: Deterministic fallback for any remaining unmatched external displays.
        for display in orderedDisplays where mapping[display.displayID] == nil {
            if let match = orderedServices.first(where: { !usedServiceIndices.contains($0.index) }) {
                assign(display, match)
            }
        }

        return mapping
    }

    public static func locationsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b || a.contains(b) || b.contains(a) {
            return true
        }
        if let tokenA = extractDisplayPortToken(from: a),
           let tokenB = extractDisplayPortToken(from: b) {
            return tokenA == tokenB
        }
        return false
    }

    private static func extractDisplayPortToken(from path: String) -> String? {
        for component in path.split(separator: "/") {
            let segment = component.split(separator: "@").first.map(String.init) ?? String(component)
            if segment.hasPrefix("dispext") || segment.hasPrefix("display") {
                if segment.last?.isNumber == true {
                    return String(component)
                }
            }
        }
        return nil
    }
}

/// Identifying metadata for an external `CGDirectDisplayID` used during hardware DDC matching.
public struct DDCDisplayIdentity: Equatable, Sendable {
    public let displayID: UInt32
    public let vendorNumber: UInt32
    public let modelNumber: UInt32
    public let serialNumber: UInt32
    public let unitNumber: UInt32
    public let name: String
    public let location: String?
    public let edid: Data?

    public init(
        displayID: UInt32,
        vendorNumber: UInt32,
        modelNumber: UInt32,
        serialNumber: UInt32,
        unitNumber: UInt32 = 0,
        name: String = "",
        location: String? = nil,
        edid: Data? = nil
    ) {
        self.displayID = displayID
        self.vendorNumber = vendorNumber
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.unitNumber = unitNumber
        self.name = name
        self.location = location
        self.edid = edid
    }
}

/// Identifying metadata for a discovered IOKit hardware DDC/CI service (`DCPAVServiceProxy` or framebuffer).
public struct DDCHardwareServiceDescriptor: Equatable, Sendable {
    public let index: Int
    public let vendorNumber: UInt32?
    public let modelNumber: UInt32?
    public let serialNumber: UInt32?
    public let productName: String?
    public let registryPath: String?
    public let edid: Data?

    public init(
        index: Int,
        vendorNumber: UInt32? = nil,
        modelNumber: UInt32? = nil,
        serialNumber: UInt32? = nil,
        productName: String? = nil,
        registryPath: String? = nil,
        edid: Data? = nil
    ) {
        self.index = index
        self.vendorNumber = vendorNumber
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.productName = productName
        self.registryPath = registryPath
        self.edid = edid
    }
}

/// Per-(display, VCP code) write coalescer and debouncer that prevents rapid slider drags
/// from flooding the slow DDC/CI I2C bus.
public struct DDCDebounceScheduler: Equatable, Sendable {
    public struct Key: Hashable, Sendable {
        public let displayID: UInt32
        public let vcpCode: DDCVCPCode

        public init(displayID: UInt32, vcpCode: DDCVCPCode) {
            self.displayID = displayID
            self.vcpCode = vcpCode
        }
    }

    public enum Decision: Equatable, Sendable {
        case sendNow(value: UInt16)
        case deferUntil(uptime: Double)
    }

    public let minimumIntervalSeconds: Double
    private var lastSentUptime: [Key: Double] = [:]
    private var pendingValues: [Key: UInt16] = [:]

    public init(minimumIntervalSeconds: Double = 0.04) {
        self.minimumIntervalSeconds = max(0.005, minimumIntervalSeconds)
    }

    /// Registers a new desired raw VCP value at `uptime`.
    public mutating func enqueue(
        displayID: UInt32,
        vcpCode: DDCVCPCode,
        value: UInt16,
        now uptime: Double
    ) -> Decision {
        let key = Key(displayID: displayID, vcpCode: vcpCode)
        if let last = lastSentUptime[key] {
            let elapsed = uptime - last
            if elapsed < minimumIntervalSeconds {
                pendingValues[key] = value
                return .deferUntil(uptime: last + minimumIntervalSeconds)
            }
        }
        pendingValues.removeValue(forKey: key)
        lastSentUptime[key] = uptime
        return .sendNow(value: value)
    }

    /// Flushes the latest coalesced value for `(displayID, vcpCode)` when the debounce timer fires.
    public mutating func flush(
        displayID: UInt32,
        vcpCode: DDCVCPCode,
        now uptime: Double
    ) -> UInt16? {
        let key = Key(displayID: displayID, vcpCode: vcpCode)
        guard let value = pendingValues.removeValue(forKey: key) else {
            return nil
        }
        lastSentUptime[key] = uptime
        return value
    }

    public mutating func clear(displayID: UInt32) {
        lastSentUptime = lastSentUptime.filter { $0.key.displayID != displayID }
        pendingValues = pendingValues.filter { $0.key.displayID != displayID }
    }

    public mutating func clearAll() {
        lastSentUptime.removeAll()
        pendingValues.removeAll()
    }
}
