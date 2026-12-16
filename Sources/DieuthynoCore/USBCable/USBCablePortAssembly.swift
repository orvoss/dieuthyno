import Foundation

// Pure (IOKit-free) port-key resolution, idle-port filtering, SMC channel matching and
// per-port assembly used by the macOS `USBCableHardwareReader`. Kept in `DieuthynoCore`
// so the logic can be unit tested without hardware.

/// Live per-port voltage / current sensor reading from the AppleSMC `D{n}` keys.
public struct USBCableSMCPortChannel: Equatable, Sendable {
    public let channel: Int
    public let uuid: String
    public let present: Bool
    public let volts: Double
    public let amps: Double

    public init(channel: Int, uuid: String, present: Bool, volts: Double, amps: Double) {
        self.channel = channel
        self.uuid = uuid
        self.present = present
        self.volts = volts
        self.amps = amps
    }
}

/// Negotiated PD contract reported by the AppleSMC `D{n}MP` / `D{n}MV` / `D{n}MI` keys.
public struct USBCableSMCPortContract: Equatable, Sendable {
    public let channel: Int
    public let uuid: String
    public let powerMW: Int
    public let voltageMV: Int
    public let currentMA: Int

    public init(channel: Int, uuid: String, powerMW: Int, voltageMV: Int, currentMA: Int) {
        self.channel = channel
        self.uuid = uuid
        self.powerMW = powerMW
        self.voltageMV = voltageMV
        self.currentMA = currentMA
    }
}

/// An `IOPortFeaturePowerSource` entry (winning PDO plus advertised options) tagged with the port it belongs to.
public struct USBCablePowerSourceCandidate: Equatable, Sendable {
    public let portKey: String?
    public let normalizedUUID: String?
    public let winning: USBPDPowerProfile?
    public let options: [USBPDPowerProfile]

    public init(
        portKey: String?,
        normalizedUUID: String?,
        winning: USBPDPowerProfile?,
        options: [USBPDPowerProfile]
    ) {
        self.portKey = portKey
        self.normalizedUUID = normalizedUUID
        self.winning = winning
        self.options = options
    }
}

/// Port-controller state read from the HPM / TCController / IOPort registry entry.
public struct USBCableRawPortState: Equatable, Sendable {
    public let serviceName: String
    public let portKind: USBCablePortKind
    public let portTypeCode: Int
    public let portNumber: Int
    public let connectionActive: Bool?
    public let plugOrientation: Int?
    public let activeCable: Bool?
    public let opticalCable: Bool?
    public let transportsActive: [String]
    public let overcurrentCount: Int
    public let connectionCount: Int?
    public let plugEventCount: Int?
    public let firmwareVersion: String?
    public let ldcmState: String?
    public let normalizedUUID: String?

    public var portKey: String {
        USBCablePortAssembly.portKey(typeCode: portTypeCode, number: portNumber)
    }

    public init(
        serviceName: String,
        portKind: USBCablePortKind,
        portTypeCode: Int,
        portNumber: Int,
        connectionActive: Bool?,
        plugOrientation: Int? = nil,
        activeCable: Bool? = nil,
        opticalCable: Bool? = nil,
        transportsActive: [String] = [],
        overcurrentCount: Int = 0,
        connectionCount: Int? = nil,
        plugEventCount: Int? = nil,
        firmwareVersion: String? = nil,
        ldcmState: String? = nil,
        normalizedUUID: String? = nil
    ) {
        self.serviceName = serviceName
        self.portKind = portKind
        self.portTypeCode = portTypeCode
        self.portNumber = portNumber
        self.connectionActive = connectionActive
        self.plugOrientation = plugOrientation
        self.activeCable = activeCable
        self.opticalCable = opticalCable
        self.transportsActive = transportsActive
        self.overcurrentCount = overcurrentCount
        self.connectionCount = connectionCount
        self.plugEventCount = plugEventCount
        self.firmwareVersion = firmwareVersion
        self.ldcmState = ldcmState
        self.normalizedUUID = normalizedUUID
    }
}

public enum USBCablePortAssembly {
    /// `PortType` code macOS assigns to MagSafe ports.
    public static let magSafePortTypeCode = 17

    // MARK: - Port Keys

    /// Canonical `"<type>/<number>"` key shared by port controllers and their child services.
    public static func portKey(typeCode: Int, number: Int) -> String {
        "\(typeCode)/\(number)"
    }

    /// Resolves the `"<type>/<number>"` key a child IOKit service (power source, SOP identity, transport)
    /// uses to point at its parent port.
    ///
    /// - Parameters:
    ///   - portType: `ParentBuiltInPortType` / `ParentPortType`, when present.
    ///   - portNumber: `ParentBuiltInPortNumber` / `ParentPortNumber`, when present.
    ///   - priority: The service's `Priority` property. Only a fallback port number for services that
    ///     already declare an explicit port type; never enough on its own, because unrelated services
    ///     (priority `1`) would otherwise collide with "USB-C Port 1" as `"0/1"`.
    /// - Returns: `nil` unless an explicit port type or port number is present.
    public static func resolveParentPortKey(portType: Int?, portNumber: Int?, priority: Int? = nil) -> String? {
        guard portType != nil || portNumber != nil else { return nil }
        let number = portNumber ?? (portType != nil ? priority.map { $0 & 0xFF } : nil)
        return Self.portKey(typeCode: portType ?? 0, number: number ?? 0)
    }

    // MARK: - Matching

    /// A child service belongs to a port when both carry a controller UUID and they agree, otherwise
    /// when the child's parent port key equals the port's key.
    public static func matches(
        candidateUUID: String?,
        candidatePortKey: String?,
        portUUID: String?,
        portKey: String
    ) -> Bool {
        if let candidateUUID, let portUUID {
            return candidateUUID == portUUID
        }
        if let candidatePortKey {
            return candidatePortKey == portKey
        }
        return false
    }

    public static func matches(_ source: USBCablePowerSourceCandidate, port: USBCableRawPortState) -> Bool {
        matches(
            candidateUUID: source.normalizedUUID,
            candidatePortKey: source.portKey,
            portUUID: port.normalizedUUID,
            portKey: port.portKey
        )
    }

    public static func matchSMCChannel(
        portUUID: String?,
        channels: [USBCableSMCPortChannel]
    ) -> USBCableSMCPortChannel? {
        guard let portUUID else { return nil }
        return channels.first { $0.uuid == portUUID }
    }

    public static func matchSMCContract(
        portUUID: String?,
        contracts: [USBCableSMCPortContract]
    ) -> USBCableSMCPortContract? {
        guard let portUUID else { return nil }
        return contracts.first { $0.uuid == portUUID }
    }

    // MARK: - Idle Port Filtering

    /// `true` when at least one port could be attached to something, so the secondary IOKit service trees
    /// (SOP identities, power sources, transports, USB devices) and per-port SMC keys are worth reading.
    /// Only ports that explicitly report `ConnectionActive == false` are considered idle; ports that do not
    /// report the flag are still scanned.
    public static func requiresSecondaryScan(connectionStates: [Bool?]) -> Bool {
        connectionStates.contains { $0 != false }
    }

    /// Port record for a port whose controller explicitly reports nothing is attached. Cached IOKit
    /// power-source / SOP / SMC contract properties that macOS retains after unplugging are ignored.
    public static func idlePort(raw: USBCableRawPortState, displayName: String) -> USBCablePortInfo {
        USBCablePortInfo(
            id: raw.serviceName,
            serviceName: raw.serviceName,
            displayName: displayName,
            portKind: raw.portKind,
            portNumber: raw.portNumber,
            isConnected: false,
            plugOrientation: nil,
            controllerActiveCable: nil,
            controllerOpticalCable: nil,
            cableIdentity: nil,
            partnerIdentity: nil,
            negotiatedPower: nil,
            offeredProfiles: [],
            livePower: nil,
            transport: USBCableTransportInfo(),
            connectedDeviceNames: [],
            overcurrentCount: raw.overcurrentCount,
            connectionCount: raw.connectionCount,
            plugEventCount: raw.plugEventCount,
            firmwareVersion: raw.firmwareVersion,
            ldcmState: raw.ldcmState
        )
    }

    // MARK: - Port Assembly

    /// Builds the final port record from the port controller state and already-matched transport / identity data.
    ///
    /// Incoming charger power (IOKit power source, SMC channel and contract) is only attributed while
    /// `isSystemPluggedIn` is true and the port controller does not report itself idle.
    public static func assemblePort(
        raw: USBCableRawPortState,
        displayName: String,
        isSystemPluggedIn: Bool,
        powerSources: [USBCablePowerSourceCandidate],
        smcChannels: [USBCableSMCPortChannel],
        smcContracts: [USBCableSMCPortContract],
        cableIdentity: USBCableIdentity?,
        partnerIdentity: USBCablePartnerIdentity?,
        transport: USBCableTransportInfo,
        attachedDeviceNames: [String]
    ) -> USBCablePortInfo {
        if raw.connectionActive == false {
            return idlePort(raw: raw, displayName: displayName)
        }

        let matchedPower: USBCablePowerSourceCandidate? = isSystemPluggedIn
            ? powerSources.first(where: { matches($0, port: raw) })
            : nil
        let matchedChannel = isSystemPluggedIn
            ? matchSMCChannel(portUUID: raw.normalizedUUID, channels: smcChannels)
            : nil
        let matchedContract = isSystemPluggedIn
            ? matchSMCContract(portUUID: raw.normalizedUUID, contracts: smcContracts)
            : nil

        var negotiatedPower = matchedPower?.winning
        if negotiatedPower == nil, let contract = matchedContract, contract.powerMW > 0 {
            negotiatedPower = USBPDPowerProfile(
                voltageMillivolts: contract.voltageMV,
                maxCurrentMilliamps: contract.currentMA,
                maxPowerMilliwatts: contract.powerMW,
                isFixedSupply: true
            )
        }

        let livePower: USBCableLivePower?
        if let channel = matchedChannel, channel.present, channel.volts > 0.5, channel.amps > 0.01 {
            livePower = USBCableLivePower(
                watts: channel.volts * channel.amps,
                voltageVolts: channel.volts,
                currentAmps: channel.amps,
                source: .smcPortChannel
            )
        } else {
            livePower = nil
        }

        let deviceNames = uniquePreservingOrder(attachedDeviceNames)

        let isConnected = (raw.connectionActive == true)
            || negotiatedPower != nil
            || (livePower?.watts ?? 0) >= 0.5
            || !raw.transportsActive.isEmpty
            || !deviceNames.isEmpty

        return USBCablePortInfo(
            id: raw.serviceName,
            serviceName: raw.serviceName,
            displayName: displayName,
            portKind: raw.portKind,
            portNumber: raw.portNumber,
            isConnected: isConnected,
            plugOrientation: raw.plugOrientation,
            controllerActiveCable: raw.activeCable,
            controllerOpticalCable: raw.opticalCable,
            cableIdentity: cableIdentity,
            partnerIdentity: partnerIdentity,
            negotiatedPower: negotiatedPower,
            offeredProfiles: matchedPower?.options ?? [],
            livePower: livePower,
            transport: transport,
            connectedDeviceNames: deviceNames,
            overcurrentCount: raw.overcurrentCount,
            connectionCount: raw.connectionCount,
            plugEventCount: raw.plugEventCount,
            firmwareVersion: raw.firmwareVersion,
            ldcmState: raw.ldcmState
        )
    }

    public static func uniquePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0).inserted }
    }
}
