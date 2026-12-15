import Darwin
import Foundation
import IOKit
import DieuthynoCore

/// Read-only macOS hardware reader for USB-C / MagSafe port controllers, USB-PD e-markers,
/// negotiated power delivery contracts, active USB3 / USB4 / DisplayPort transports,
/// connected USB devices, `AppleSmartBattery`, and optional `AppleSMC` live power sensors.
public actor USBCableHardwareReader {
    private static let portControllerClasses: [String] = [
        "AppleHPMInterfaceType10",
        "AppleHPMInterfaceType11",
        "AppleHPMInterfaceType12",
        "AppleHPMInterfaceType18",
        "AppleTCControllerType10",
        "AppleTCControllerType11",
        "IOPort"
    ]

    private static let sopIdentityClasses: [String] = [
        "IOPortTransportComponentCCUSBPDSOP",
        "IOPortTransportComponentCCUSBPDSOPp",
        "IOPortTransportComponentCCUSBPDSOPpp"
    ]

    private static let magSafePortTypeCode = 17

    private let smcReader = ReadOnlySMCPowerClient()

    public init() {}

    /// Captures a complete point-in-time snapshot of all USB-C / MagSafe ports and power metering.
    public func sample(now: Date = Date()) -> USBCableSnapshot {
        let appleSilicon = Self.detectAppleSilicon()
        let rawPorts = Self.readPortControllers()
        let sopIdentities = Self.readSOPIdentities()
        let powerSources = Self.readPowerSources()
        let usb3Transports = Self.readUSB3Transports()
        let cioCapabilities = Self.readCIOCapabilities()
        let displayTransports = Self.readDisplayPortTransports()
        let usbDevices = Self.readConnectedUSBDevices()

        let batteryInfo = Self.readAppleSmartBattery()
        let smcAvailable = smcReader.open()
        let smcChannels = smcAvailable ? smcReader.readPortPowerChannels() : []
        let smcContracts = smcAvailable ? smcReader.readPortContracts() : []
        let smcDCIn = smcAvailable ? smcReader.readSystemDCIn() : nil
        let smcBatteryDischargeMW = smcAvailable ? smcReader.readBatteryPowerMW() : nil

        let systemPower = Self.buildSystemPowerSummary(
            battery: batteryInfo,
            smcDCIn: smcDCIn,
            smcBatteryDischargeMW: smcBatteryDischargeMW,
            smcAvailable: smcAvailable
        )

        var ports: [USBCablePortInfo] = rawPorts.map { rawPort in
            let matchedIdentities = sopIdentities.filter { $0.matches(port: rawPort) }
            let cableRaw = matchedIdentities.first(where: { $0.isCableEndpoint })
            let partnerRaw = matchedIdentities.first(where: { $0.endpoint == .sop })

            let cableIdentity: USBCableIdentity? = cableRaw.map { raw in
                USBCableIdentity.from(
                    vendorID: raw.vendorID,
                    productID: raw.productID,
                    bcdDevice: raw.bcdDevice,
                    specRevision: raw.specRevision,
                    rawVDOs: raw.vdos
                )
            }

            let partnerIdentity: USBCablePartnerIdentity? = partnerRaw.map { raw in
                let header = raw.vdos.first.map { USBPDCableVDODecoder.decodeIDHeader($0) }
                return USBCablePartnerIdentity(
                    vendorID: raw.vendorID,
                    productID: raw.productID,
                    specRevision: raw.specRevision,
                    idHeader: header
                )
            }

            let matchedPower = powerSources.first(where: { $0.matches(port: rawPort) })
            let matchedSMCChannel = smcChannels.first(where: { channel in
                guard let portUUID = rawPort.normalizedUUID else { return false }
                return channel.uuid == portUUID
            })
            let matchedSMCContract = smcContracts.first(where: { contract in
                guard let portUUID = rawPort.normalizedUUID else { return false }
                return contract.uuid == portUUID
            })

            var negotiatedPower = matchedPower?.winning
            if negotiatedPower == nil, let smcContract = matchedSMCContract, smcContract.powerMW > 0 {
                negotiatedPower = USBPDPowerProfile(
                    voltageMillivolts: smcContract.voltageMV,
                    maxCurrentMilliamps: smcContract.currentMA,
                    maxPowerMilliwatts: smcContract.powerMW,
                    isFixedSupply: true
                )
            }

            let offeredProfiles = matchedPower?.options ?? []

            let livePower: USBCableLivePower?
            if let ch = matchedSMCChannel, ch.present, ch.volts > 0.5, ch.amps > 0.01 {
                livePower = USBCableLivePower(
                    watts: ch.volts * ch.amps,
                    voltageVolts: ch.volts,
                    currentAmps: ch.amps,
                    source: .smcPortChannel
                )
            } else {
                livePower = nil
            }

            let usb3 = usb3Transports.first(where: { $0.matches(port: rawPort) })
            let cio = cioCapabilities.first(where: { $0.matches(port: rawPort) })
            let dp = displayTransports.first(where: { $0.matches(port: rawPort) })

            let transport = USBCableTransportInfo(
                activeTransports: rawPort.transportsActive,
                usb3SignalingDescription: usb3?.signalingDescription,
                usb3MaxGbps: usb3?.maxGbps,
                usbDataRole: usb3?.dataRole,
                cioCableGeneration: cio?.cableGeneration ?? cio?.generation,
                cioLinkSpeedGbps: cio?.speedGbps,
                cioAsymmetricMode: cio?.asymmetricModeSupported,
                displayPort: dp?.displayInfo
            )

            let attachedDevices = usbDevices
                .filter { $0.matches(port: rawPort) }
                .map(\.name)

            let isConnected = rawPort.connectionActive
                || negotiatedPower != nil
                || (livePower?.watts ?? 0) >= 0.5
                || !rawPort.transportsActive.isEmpty
                || !attachedDevices.isEmpty

            return USBCablePortInfo(
                id: rawPort.serviceName,
                serviceName: rawPort.serviceName,
                displayName: Self.friendlyPortName(
                    serviceName: rawPort.serviceName,
                    portKind: rawPort.portKind,
                    portNumber: rawPort.portNumber
                ),
                portKind: rawPort.portKind,
                portNumber: rawPort.portNumber,
                isConnected: isConnected,
                plugOrientation: rawPort.plugOrientation,
                controllerActiveCable: rawPort.activeCable,
                controllerOpticalCable: rawPort.opticalCable,
                cableIdentity: cableIdentity,
                partnerIdentity: partnerIdentity,
                negotiatedPower: negotiatedPower,
                offeredProfiles: offeredProfiles,
                livePower: livePower,
                transport: transport,
                connectedDeviceNames: Self.uniquePreservingOrder(attachedDevices),
                overcurrentCount: rawPort.overcurrentCount,
                connectionCount: rawPort.connectionCount,
                plugEventCount: rawPort.plugEventCount,
                firmwareVersion: rawPort.firmwareVersion,
                ldcmState: rawPort.ldcmState
            )
        }

        // Synthesize fallback contract / live DC-in attribution when an active port is charging
        // on machines (such as M1 Pro/Max/Ultra) that omit `IOPortFeaturePowerSource` or per-port SMC keys.
        ports = Self.applyFallbackChargingAttribution(ports: ports, battery: batteryInfo, systemPower: systemPower)

        return USBCableSnapshot(
            timestamp: now,
            isAppleSilicon: appleSilicon,
            ports: ports,
            systemPower: systemPower
        )
    }

    /// Closes the underlying read-only SMC connection when the utility stops.
    public func closeConnections() {
        smcReader.close()
    }

    // MARK: - Fallback Attribution

    private static func applyFallbackChargingAttribution(
        ports: [USBCablePortInfo],
        battery: RawBatteryReading?,
        systemPower: USBCableSystemPowerSummary
    ) -> [USBCablePortInfo] {
        guard systemPower.isPluggedIn else { return ports }

        let hasAnyNegotiated = ports.contains { ($0.negotiatedPower?.maxPowerWatts ?? 0) > 0 }
        let hasAnyLivePortPower = ports.contains { ($0.livePower?.watts ?? 0) >= 0.5 }

        // If a single port has a negotiated contract but no per-port SMC channel, mirror system DC-in power to it.
        if !hasAnyLivePortPower,
           let dcInWatts = systemPower.dcInWatts,
           dcInWatts >= 0.5 {
            let chargingIndices = ports.indices.filter { ($0 < ports.count) && (ports[$0].negotiatedPower?.maxPowerWatts ?? 0) > 0 }
            if chargingIndices.count == 1, let idx = chargingIndices.first {
                var updated = ports
                let p = updated[idx]
                updated[idx] = USBCablePortInfo(
                    id: p.id,
                    serviceName: p.serviceName,
                    displayName: p.displayName,
                    portKind: p.portKind,
                    portNumber: p.portNumber,
                    isConnected: p.isConnected,
                    plugOrientation: p.plugOrientation,
                    controllerActiveCable: p.controllerActiveCable,
                    controllerOpticalCable: p.controllerOpticalCable,
                    cableIdentity: p.cableIdentity,
                    partnerIdentity: p.partnerIdentity,
                    negotiatedPower: p.negotiatedPower,
                    offeredProfiles: p.offeredProfiles,
                    livePower: USBCableLivePower(
                        watts: dcInWatts,
                        voltageVolts: systemPower.dcInVolts,
                        currentAmps: systemPower.dcInAmps,
                        source: systemPower.dcInSource ?? .smcSystemDCIn
                    ),
                    transport: p.transport,
                    connectedDeviceNames: p.connectedDeviceNames,
                    overcurrentCount: p.overcurrentCount,
                    connectionCount: p.connectionCount,
                    plugEventCount: p.plugEventCount,
                    firmwareVersion: p.firmwareVersion,
                    ldcmState: p.ldcmState
                )
                return updated
            }
        }

        // If no port reported `IOPortFeaturePowerSource` or SMC contract, synthesize from `AppleSmartBattery` `AdapterDetails`.
        guard !hasAnyNegotiated,
              let adapterWatts = battery?.adapterWatts,
              adapterWatts > 0
        else {
            return ports
        }

        let targetIndex: Int?
        if let magSafeIdx = ports.firstIndex(where: { $0.portKind == .magSafe && $0.isConnected }) {
            targetIndex = magSafeIdx
        } else {
            let connectedUSBC = ports.indices.filter { ports[$0].portKind == .usbC && ports[$0].isConnected }
            targetIndex = connectedUSBC.count == 1 ? connectedUSBC.first : nil
        }

        guard let idx = targetIndex else { return ports }
        let p = ports[idx]

        let voltageMV = battery?.adapterVoltageMV ?? 20_000
        let currentMA = battery?.adapterCurrentMA ?? ((adapterWatts * 1_000_000) / max(1, voltageMV))
        let synthesizedContract = USBPDPowerProfile(
            voltageMillivolts: voltageMV,
            maxCurrentMilliamps: currentMA,
            maxPowerMilliwatts: adapterWatts * 1000,
            isFixedSupply: true
        )

        let synthesizedOffered: [USBPDPowerProfile] = p.offeredProfiles.isEmpty
            ? (battery?.hvcProfiles ?? [])
            : p.offeredProfiles

        let livePower: USBCableLivePower?
        if let existing = p.livePower {
            livePower = existing
        } else if let dcInWatts = systemPower.dcInWatts, dcInWatts >= 0.5 {
            livePower = USBCableLivePower(
                watts: dcInWatts,
                voltageVolts: systemPower.dcInVolts,
                currentAmps: systemPower.dcInAmps,
                source: systemPower.dcInSource ?? .batteryTelemetry
            )
        } else {
            livePower = nil
        }

        var updated = ports
        updated[idx] = USBCablePortInfo(
            id: p.id,
            serviceName: p.serviceName,
            displayName: p.displayName,
            portKind: p.portKind,
            portNumber: p.portNumber,
            isConnected: true,
            plugOrientation: p.plugOrientation,
            controllerActiveCable: p.controllerActiveCable,
            controllerOpticalCable: p.controllerOpticalCable,
            cableIdentity: p.cableIdentity,
            partnerIdentity: p.partnerIdentity,
            negotiatedPower: synthesizedContract,
            offeredProfiles: synthesizedOffered,
            livePower: livePower,
            transport: p.transport,
            connectedDeviceNames: p.connectedDeviceNames,
            overcurrentCount: p.overcurrentCount,
            connectionCount: p.connectionCount,
            plugEventCount: p.plugEventCount,
            firmwareVersion: p.firmwareVersion,
            ldcmState: p.ldcmState
        )
        return updated
    }

    // MARK: - Port Controllers (HPM / TCController / IOPort)

    private struct RawPortController {
        let entryID: UInt64
        let serviceName: String
        let portKind: USBCablePortKind
        let portTypeCode: Int
        let portNumber: Int
        let connectionActive: Bool
        let plugOrientation: Int?
        let activeCable: Bool?
        let opticalCable: Bool?
        let transportsActive: [String]
        let overcurrentCount: Int
        let connectionCount: Int?
        let plugEventCount: Int?
        let firmwareVersion: String?
        let ldcmState: String?
        let normalizedUUID: String?

        var portKey: String {
            "\(portTypeCode)/\(portNumber)"
        }
    }

    private static func readPortControllers() -> [RawPortController] {
        var seenEntryIDs: Set<UInt64> = []
        var results: [RawPortController] = []

        for className in portControllerClasses {
            let found = enumerateServices(matchingClass: className) { service -> RawPortController? in
                var entryID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else {
                    return nil
                }

                let serviceName = registryEntryName(service)
                guard serviceName.hasPrefix("Port-") else {
                    return nil
                }

                let portTypeDesc = readProperty(service, key: "PortTypeDescription") as? String
                let portKind: USBCablePortKind
                if portTypeDesc == "USB-C" {
                    portKind = .usbC
                } else if portTypeDesc?.hasPrefix("MagSafe") == true {
                    portKind = .magSafe
                } else {
                    return nil
                }

                let portTypeCode = intValue(readProperty(service, key: "PortType")) ?? (portKind == .magSafe ? magSafePortTypeCode : 0)
                let portNumber = intValue(readProperty(service, key: "PortNumber")) ?? parsePortNumber(from: serviceName) ?? 0
                let connectionActive = boolValue(readProperty(service, key: "ConnectionActive")) ?? false
                let plugOrientation = intValue(readProperty(service, key: "PlugOrientation"))
                let activeCable = boolValue(readProperty(service, key: "ActiveCable"))
                let opticalCable = boolValue(readProperty(service, key: "OpticalCable"))
                let transportsActive = stringArrayValue(readProperty(service, key: "TransportsActive"))
                let overcurrentCount = intValue(readProperty(service, key: "Overcurrent Count")) ?? 0
                let connectionCount = intValue(readProperty(service, key: "ConnectionCount"))
                let plugEventCount = intValue(readProperty(service, key: "Plug Event Count"))
                let firmwareVersion = hexStringValue(readProperty(service, key: "FW Version"))
                let ldcmState = nonEmptyString(readProperty(service, key: "LDCM_StateDescription"))
                let uuid = normalizeUUID(hpmControllerUUID(for: service))

                return RawPortController(
                    entryID: entryID,
                    serviceName: serviceName,
                    portKind: portKind,
                    portTypeCode: portTypeCode,
                    portNumber: portNumber,
                    connectionActive: connectionActive,
                    plugOrientation: plugOrientation,
                    activeCable: activeCable,
                    opticalCable: opticalCable,
                    transportsActive: transportsActive,
                    overcurrentCount: overcurrentCount,
                    connectionCount: connectionCount,
                    plugEventCount: plugEventCount,
                    firmwareVersion: firmwareVersion,
                    ldcmState: ldcmState,
                    normalizedUUID: uuid
                )
            }

            for port in found where seenEntryIDs.insert(port.entryID).inserted {
                results.append(port)
            }
        }

        // Stable ordering: USB-C ports sorted by port number/name, MagSafe alongside in stable order.
        results.sort { lhs, rhs in
            if lhs.portKind != rhs.portKind {
                return lhs.portKind == .usbC
            }
            if lhs.portNumber != rhs.portNumber {
                return lhs.portNumber < rhs.portNumber
            }
            return lhs.serviceName < rhs.serviceName
        }

        return results
    }

    // MARK: - USB-PD SOP / SOP' Identities

    private enum RawSOPEndpoint {
        case sop
        case sopPrime
        case sopDoublePrime
        case unknown
    }

    private struct RawSOPIdentity {
        let entryID: UInt64
        let endpoint: RawSOPEndpoint
        let portKey: String
        let normalizedUUID: String?
        let vendorID: Int
        let productID: Int
        let bcdDevice: Int
        let specRevision: Int
        let vdos: [UInt32]

        var isCableEndpoint: Bool {
            endpoint == .sopPrime || endpoint == .sopDoublePrime
        }

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            return portKey == port.portKey
        }
    }

    private static func readSOPIdentities() -> [RawSOPIdentity] {
        var seen: Set<UInt64> = []
        var results: [RawSOPIdentity] = []

        for className in sopIdentityClasses {
            let found = enumerateServices(matchingClass: className) { service -> RawSOPIdentity? in
                var entryID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else {
                    return nil
                }

                let endpoint = resolveSOPEndpoint(service: service, className: className)
                let parent = parentPortKey(service: service)
                let uuid = normalizeUUID(hpmControllerUUID(for: service))
                let specRev = intValue(readProperty(service, key: "Specification Revision")) ?? 0

                let metadata = (readProperty(service, key: "Metadata") as? [String: Any]) ?? [:]
                let vendorID = intValue(metadata["Vendor ID"])
                    ?? intValue(metadata["Vendor ID (SOP1)"])
                    ?? intValue(readProperty(service, key: "Vendor ID (SOP1)"))
                    ?? intValue(readProperty(service, key: "Vendor ID"))
                    ?? 0
                let productID = intValue(metadata["Product ID"])
                    ?? intValue(metadata["Product ID (SOP1)"])
                    ?? intValue(readProperty(service, key: "Product ID (SOP1)"))
                    ?? intValue(readProperty(service, key: "Product ID"))
                    ?? 0
                let bcdDevice = intValue(metadata["bcdDevice"]) ?? 0

                let vdos: [UInt32] = ((metadata["VDOs"] as? [Any]) ?? []).compactMap { raw in
                    guard let data = raw as? Data else { return nil }
                    return USBPDCableVDODecoder.decodeVDO(fromLittleEndianData: data)
                }

                return RawSOPIdentity(
                    entryID: entryID,
                    endpoint: endpoint,
                    portKey: parent,
                    normalizedUUID: uuid,
                    vendorID: vendorID,
                    productID: productID,
                    bcdDevice: bcdDevice,
                    specRevision: specRev,
                    vdos: vdos
                )
            }

            for item in found where seen.insert(item.entryID).inserted {
                results.append(item)
            }
        }

        // MagSafe 3 cables publish SOP1 vendor/product IDs on `IOPortTransportStateCC` when active.
        let magSafeFound = enumerateServices(matchingClass: "IOPortTransportStateCC") { service -> RawSOPIdentity? in
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else {
                return nil
            }
            let parentType = intValue(readProperty(service, key: "ParentBuiltInPortType"))
                ?? intValue(readProperty(service, key: "ParentPortType"))
                ?? 0
            guard parentType == magSafePortTypeCode else { return nil }
            guard boolValue(readProperty(service, key: "Active")) == true else { return nil }
            guard let vendorID = intValue(readProperty(service, key: "Vendor ID (SOP1)")),
                  let productID = intValue(readProperty(service, key: "Product ID (SOP1)"))
            else {
                return nil
            }

            let parent = parentPortKey(service: service)
            let uuid = normalizeUUID(hpmControllerUUID(for: service))
            let specRev = intValue(readProperty(service, key: "Specification Revision")) ?? 0

            return RawSOPIdentity(
                entryID: entryID,
                endpoint: .sopPrime,
                portKey: parent,
                normalizedUUID: uuid,
                vendorID: vendorID,
                productID: productID,
                bcdDevice: 0,
                specRevision: specRev,
                vdos: []
            )
        }

        for item in magSafeFound where seen.insert(item.entryID).inserted {
            results.append(item)
        }

        return results
    }

    private static func resolveSOPEndpoint(service: io_service_t, className: String) -> RawSOPEndpoint {
        let label = (readProperty(service, key: "ComponentName") as? String)
            ?? (readProperty(service, key: "AddressDescription") as? String)
            ?? (readProperty(service, key: "Address Description") as? String)
        if let label {
            switch label {
            case "SOP": return .sop
            case "SOP'": return .sopPrime
            case "SOP''": return .sopDoublePrime
            default: break
            }
        }
        if className.hasSuffix("SOPpp") { return .sopDoublePrime }
        if className.hasSuffix("SOPp") { return .sopPrime }
        if className.hasSuffix("SOP") { return .sop }
        return .unknown
    }

    // MARK: - Power Sources (`IOPortFeaturePowerSource`)

    private struct RawPowerSource {
        let portKey: String
        let normalizedUUID: String?
        let winning: USBPDPowerProfile?
        let options: [USBPDPowerProfile]

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            return portKey == port.portKey
        }
    }

    private static func readPowerSources() -> [RawPowerSource] {
        enumerateServices(matchingClass: "IOPortFeaturePowerSource") { service -> RawPowerSource? in
            let parent = parentPortKey(service: service)
            let uuid = normalizeUUID(hpmControllerUUID(for: service))
            let winning = parsePowerOption(readProperty(service, key: "WinningPowerSourceOption"))
            let options = parsePowerOptions(readProperty(service, key: "PowerSourceOptions"))
            guard winning != nil || !options.isEmpty else { return nil }
            return RawPowerSource(
                portKey: parent,
                normalizedUUID: uuid,
                winning: winning,
                options: options
            )
        }
    }

    private static func parsePowerOptions(_ value: Any?) -> [USBPDPowerProfile] {
        let rawItems: [Any]
        if let set = value as? NSSet {
            rawItems = set.allObjects
        } else if let array = value as? [Any] {
            rawItems = array
        } else {
            return []
        }

        return rawItems
            .compactMap { parsePowerOption($0) }
            .sorted { $0.maxPowerMilliwatts > $1.maxPowerMilliwatts }
    }

    private static func parsePowerOption(_ value: Any?) -> USBPDPowerProfile? {
        guard let dict = value as? [String: Any] else { return nil }
        let voltageMV = intValue(dict["Voltage (mV)"]) ?? 0
        let currentMA = intValue(dict["Max Current (mA)"]) ?? 0
        let powerMW = intValue(dict["Max Power (mW)"]) ?? ((voltageMV * currentMA) / 1000)
        guard voltageMV > 0 else { return nil }

        let classString = dict["Class"] as? String
        let isFixed = (classString == nil) || (classString == "IOPortFeaturePowerSourceOptionFixed")

        return USBPDPowerProfile(
            voltageMillivolts: voltageMV,
            maxCurrentMilliamps: currentMA,
            maxPowerMilliwatts: powerMW,
            isFixedSupply: isFixed
        )
    }

    // MARK: - Active Transports (USB3, CIO/Thunderbolt, DisplayPort)

    private struct RawUSB3Transport {
        let portKey: String
        let normalizedUUID: String?
        let signalingDescription: String?
        let maxGbps: Double?
        let dataRole: String?

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            return portKey == port.portKey
        }
    }

    private static func readUSB3Transports() -> [RawUSB3Transport] {
        enumerateServices(matchingClass: "IOPortTransportStateUSB3") { service -> RawUSB3Transport? in
            if boolValue(readProperty(service, key: "Active")) == false {
                return nil
            }
            let parent = parentPortKey(service: service)
            let uuid = normalizeUUID(hpmControllerUUID(for: service))
            let signalingDesc = nonEmptyString(readProperty(service, key: "SuperSpeedSignalingDescription"))
            let signalingRaw = intValue(readProperty(service, key: "SuperSpeedSignaling"))
            let dataRole = nonEmptyString(readProperty(service, key: "DataRole"))
                ?? nonEmptyString(readProperty(service, key: "PortDataRole"))

            let maxGbps = parseUSB3SpeedGbps(description: signalingDesc, rawEnum: signalingRaw)
            return RawUSB3Transport(
                portKey: parent,
                normalizedUUID: uuid,
                signalingDescription: signalingDesc,
                maxGbps: maxGbps,
                dataRole: dataRole
            )
        }
    }

    private static func parseUSB3SpeedGbps(description: String?, rawEnum: Int?) -> Double? {
        if let desc = description?.lowercased() {
            if desc.contains("20") { return 20.0 }
            if desc.contains("10") { return 10.0 }
            if desc.contains("5") { return 5.0 }
        }
        switch rawEnum {
        case 1: return 5.0
        case 2: return 10.0
        case 3: return 20.0
        default: return nil
        }
    }

    private struct RawCIOCapability {
        let portKey: String
        let normalizedUUID: String?
        let cableGeneration: Int?
        let generation: Int?
        let speedGbps: Double?
        let asymmetricModeSupported: Bool?

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            return portKey == port.portKey
        }
    }

    private static func readCIOCapabilities() -> [RawCIOCapability] {
        enumerateServices(matchingClass: "IOPortTransportStateCIO") { service -> RawCIOCapability? in
            if boolValue(readProperty(service, key: "Active")) == false {
                return nil
            }
            let parent = parentPortKey(service: service)
            let uuid = normalizeUUID(hpmControllerUUID(for: service))
            let cableGen = intValue(readProperty(service, key: "CableGeneration"))
            let gen = intValue(readProperty(service, key: "Generation"))
            let rawSpeed = intValue(readProperty(service, key: "CableSpeed"))
            let asymmetric = boolValue(readProperty(service, key: "AsymmetricModeSupported"))

            let speedGbps: Double?
            if let rawSpeed, rawSpeed > 0 {
                // CableSpeed on macOS CIO is reported either as Gbps (e.g. 20, 40, 80) or generation enum (1..4).
                switch rawSpeed {
                case 1: speedGbps = 10.0
                case 2: speedGbps = 20.0
                case 3: speedGbps = 40.0
                case 4: speedGbps = 80.0
                default: speedGbps = Double(rawSpeed)
                }
            } else if let effectiveGen = cableGen ?? gen {
                switch effectiveGen {
                case 2: speedGbps = 20.0
                case 3: speedGbps = 40.0
                case 4: speedGbps = 80.0
                default: speedGbps = nil
                }
            } else {
                speedGbps = nil
            }

            return RawCIOCapability(
                portKey: parent,
                normalizedUUID: uuid,
                cableGeneration: cableGen,
                generation: gen,
                speedGbps: speedGbps,
                asymmetricModeSupported: asymmetric
            )
        }
    }

    private struct RawDisplayPortTransport {
        let portKey: String
        let normalizedUUID: String?
        let displayInfo: USBCableDisplayInfo

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            return portKey == port.portKey
        }
    }

    private static func readDisplayPortTransports() -> [RawDisplayPortTransport] {
        enumerateServices(matchingClass: "IOPortTransportStateDisplayPort") { service -> RawDisplayPortTransport? in
            guard boolValue(readProperty(service, key: "Active")) == true else {
                return nil
            }
            let parent = parentPortKey(service: service)
            let uuid = normalizeUUID(hpmControllerUUID(for: service))
            let metadata = readProperty(service, key: "Metadata") as? [String: Any]

            let monitorName = nonEmptyString(readProperty(service, key: "ProductName"))
                ?? nonEmptyString(metadata?["ProductName"])
            let mfrName = nonEmptyString(readProperty(service, key: "ManufacturerName"))
                ?? nonEmptyString(metadata?["ManufacturerName"])
            let laneCount = intValue(readProperty(service, key: "LaneCount"))
            let maxLaneCount = intValue(readProperty(service, key: "MaxLaneCount"))
            let linkRateDesc = nonEmptyString(readProperty(service, key: "LinkRateDescription"))
            let tunneled = boolValue(readProperty(service, key: "Tunneled")) ?? false

            let info = USBCableDisplayInfo(
                monitorName: monitorName,
                manufacturerName: mfrName,
                laneCount: laneCount,
                maxLaneCount: maxLaneCount,
                linkRateDescription: linkRateDesc,
                isTunneled: tunneled
            )

            return RawDisplayPortTransport(
                portKey: parent,
                normalizedUUID: uuid,
                displayInfo: info
            )
        }
    }

    // MARK: - Connected External USB Devices

    private struct RawUSBDevice {
        let name: String
        let portName: String?
        let normalizedUUID: String?

        func matches(port: RawPortController) -> Bool {
            if let uuid = normalizedUUID, let portUUID = port.normalizedUUID {
                return uuid == portUUID
            }
            if let portName {
                return portName == port.serviceName
            }
            return false
        }
    }

    private static func readConnectedUSBDevices() -> [RawUSBDevice] {
        enumerateServices(matchingClass: "IOUSBHostDevice") { service -> RawUSBDevice? in
            // Skip built-in Apple devices and USB hubs so only meaningful plugged-in peripherals appear.
            if boolValue(readProperty(service, key: "Built-In")) == true {
                return nil
            }
            let deviceClass = intValue(readProperty(service, key: "bDeviceClass")) ?? 0
            if deviceClass == 9 { // USB Hub class
                return nil
            }

            let rawName = nonEmptyString(readProperty(service, key: "USB Product Name"))
                ?? nonEmptyString(readProperty(service, key: "kUSBProductString"))
                ?? nonEmptyString(registryEntryName(service))
            guard let name = rawName else { return nil }
            let lower = name.lowercased()
            if lower.contains("root hub") || lower.contains("usb hub") {
                return nil
            }

            let (portName, uuid) = findAncestorPortInfo(for: service)
            guard portName != nil || uuid != nil else { return nil }

            return RawUSBDevice(name: name, portName: portName, normalizedUUID: uuid)
        }
    }

    private static func findAncestorPortInfo(for service: io_service_t) -> (portName: String?, uuid: String?) {
        var current = service
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        var foundPortName: String?
        var foundUUID: String?

        for _ in 0..<14 {
            let entryName = registryEntryName(current)
            if foundPortName == nil, entryName.hasPrefix("Port-USB-C@") {
                foundPortName = entryName
            }

            let cls = objectClassName(current)
            if foundUUID == nil, isHPMControllerClass(cls) {
                foundUUID = normalizeUUID(nonEmptyString(readProperty(current, key: "UUID")))
            }

            if foundPortName != nil && foundUUID != nil {
                break
            }

            var parent: io_service_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
                break
            }
            IOObjectRelease(current)
            current = parent
        }

        return (foundPortName, foundUUID)
    }

    // MARK: - AppleSmartBattery & System Power

    private struct RawBatteryReading {
        let hasBattery: Bool
        let chargePercent: Int?
        let isPluggedIn: Bool
        let isCharging: Bool
        let batteryWatts: Double?
        let systemPowerInWatts: Double?
        let systemVoltageInVolts: Double?
        let systemCurrentInAmps: Double?
        let adapterWatts: Int?
        let adapterVoltageMV: Int?
        let adapterCurrentMA: Int?
        let adapterName: String?
        let adapterManufacturer: String?
        let hvcProfiles: [USBPDPowerProfile]
    }

    private static func readAppleSmartBattery() -> RawBatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(service) }

        // Basic battery / power-source state comes from the shared `PowerHardwareMonitor` parser so every
        // utility agrees; only USB-C / PD-specific `AppleSmartBattery` keys are read directly below.
        let hardware = PowerHardwareMonitor.sampleCurrentHardware()
        let installed = hardware.hasBattery
        let isPluggedIn = hardware.isPluggedIn
        let isCharging = hardware.isCharging
        let chargePercent: Int? = installed ? hardware.percentage : nil
        let batteryWatts: Double? = installed ? hardware.batteryWatts : nil

        let telemetry = readProperty(service, key: "PowerTelemetryData") as? [String: Any]
        let sysPowerInMW = intValue(telemetry?["SystemPowerIn"])
        let sysVoltInMV = intValue(telemetry?["SystemVoltageIn"])
        let sysCurrInMA = intValue(telemetry?["SystemCurrentIn"])

        let systemPowerInWatts = sysPowerInMW.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
        let systemVoltageInVolts = sysVoltInMV.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
        let systemCurrentInAmps = sysCurrInMA.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }

        let adapter = readProperty(service, key: "AdapterDetails") as? [String: Any]
        let adapterWatts = hardware.adapterWatts ?? intValue(adapter?["Watts"]).flatMap { $0 > 0 ? $0 : nil }
        let adapterVoltageMV = intValue(adapter?["AdapterVoltage"]).flatMap { $0 > 0 ? $0 : nil }
        let adapterCurrentMA = intValue(adapter?["Current"]).flatMap { $0 > 0 ? $0 : nil }
        let adapterName = nonEmptyString(adapter?["Name"]) ?? nonEmptyString(adapter?["Description"])
        let adapterManufacturer = nonEmptyString(adapter?["Manufacturer"])

        var hvcProfiles: [USBPDPowerProfile] = []
        if let menu = adapter?["UsbHvcMenu"] as? [[String: Any]] {
            hvcProfiles = menu.compactMap { entry in
                guard let mv = intValue(entry["MaxVoltage"]),
                      let ma = intValue(entry["MaxCurrent"]),
                      mv > 0
                else { return nil }
                return USBPDPowerProfile(voltageMillivolts: mv, maxCurrentMilliamps: ma, isFixedSupply: true)
            }
        }

        return RawBatteryReading(
            hasBattery: installed,
            chargePercent: chargePercent,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            batteryWatts: batteryWatts,
            systemPowerInWatts: systemPowerInWatts,
            systemVoltageInVolts: systemVoltageInVolts,
            systemCurrentInAmps: systemCurrentInAmps,
            adapterWatts: isPluggedIn ? adapterWatts : nil,
            adapterVoltageMV: isPluggedIn ? adapterVoltageMV : nil,
            adapterCurrentMA: isPluggedIn ? adapterCurrentMA : nil,
            adapterName: isPluggedIn ? adapterName : nil,
            adapterManufacturer: isPluggedIn ? adapterManufacturer : nil,
            hvcProfiles: isPluggedIn ? hvcProfiles : []
        )
    }

    private static func buildSystemPowerSummary(
        battery: RawBatteryReading?,
        smcDCIn: ReadOnlySMCPowerClient.SystemDCIn?,
        smcBatteryDischargeMW: Int?,
        smcAvailable: Bool
    ) -> USBCableSystemPowerSummary {
        let hasBattery = battery?.hasBattery ?? false
        let isPluggedIn = battery?.isPluggedIn ?? !hasBattery
        let isCharging = battery?.isCharging ?? false

        // Prefer live SMC DC-in rail (~1 Hz) when externally powered; fall back to AppleSmartBattery PowerTelemetryData.
        let dcInWatts: Double?
        let dcInVolts: Double?
        let dcInAmps: Double?
        let dcInSource: USBCablePowerMeterSource?

        if isPluggedIn, let smc = smcDCIn, smc.watts > 0.2 {
            dcInWatts = smc.watts
            dcInVolts = smc.volts
            dcInAmps = smc.amps
            dcInSource = .smcSystemDCIn
        } else if isPluggedIn, let telemetryWatts = battery?.systemPowerInWatts, telemetryWatts > 0.2 {
            dcInWatts = telemetryWatts
            dcInVolts = battery?.systemVoltageInVolts
            dcInAmps = battery?.systemCurrentInAmps
            dcInSource = .batteryTelemetry
        } else {
            dcInWatts = nil
            dcInVolts = nil
            dcInAmps = nil
            dcInSource = nil
        }

        let effectiveBatteryWatts: Double?
        if hasBattery && !isPluggedIn, let dischargeMW = smcBatteryDischargeMW, dischargeMW > 0 {
            effectiveBatteryWatts = -Double(dischargeMW) / 1000.0
        } else {
            effectiveBatteryWatts = battery?.batteryWatts
        }

        return USBCableSystemPowerSummary(
            hasBattery: hasBattery,
            chargePercent: battery?.chargePercent,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            dcInWatts: dcInWatts,
            dcInVolts: dcInVolts,
            dcInAmps: dcInAmps,
            dcInSource: dcInSource,
            batteryWatts: effectiveBatteryWatts,
            adapterRatedWatts: battery?.adapterWatts,
            adapterVoltageMV: battery?.adapterVoltageMV,
            adapterCurrentMA: battery?.adapterCurrentMA,
            adapterName: battery?.adapterName,
            adapterManufacturer: battery?.adapterManufacturer,
            smcAvailable: smcAvailable
        )
    }

    // MARK: - IOKit Helpers

    private static func detectAppleSilicon() -> Bool {
        #if arch(arm64)
        return true
        #else
        var isARM64: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &isARM64, &size, nil, 0) == 0 {
            return isARM64 == 1
        }
        return false
        #endif
    }

    private static func enumerateServices<T>(
        matchingClass className: String,
        transform: (io_service_t) -> T?
    ) -> [T] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching(className),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        for attempt in 0..<3 {
            var collected: [T] = []
            var sawAny = false
            var service = IOIteratorNext(iterator)
            while service != IO_OBJECT_NULL {
                sawAny = true
                defer { IOObjectRelease(service) }
                if let item = transform(service) {
                    collected.append(item)
                }
                service = IOIteratorNext(iterator)
            }

            let invalidated = sawAny && IOIteratorIsValid(iterator) == 0
            if !invalidated || attempt == 2 {
                return collected
            }
            IOIteratorReset(iterator)
        }
        return []
    }

    private static func readProperty(_ service: io_service_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func registryEntryName(_ entry: io_registry_entry_t) -> String {
        var nameBuf = [CChar](repeating: 0, count: 128)
        let status = IORegistryEntryGetName(entry, &nameBuf)
        guard status == KERN_SUCCESS else { return "" }
        return String(cString: nameBuf)
    }

    private static func objectClassName(_ object: io_object_t) -> String {
        var classBuf = [CChar](repeating: 0, count: 128)
        let status = IOObjectGetClass(object, &classBuf)
        guard status == KERN_SUCCESS else { return "" }
        return String(cString: classBuf)
    }

    private static func isHPMControllerClass(_ className: String) -> Bool {
        className == "AppleHPMDevice" || className.hasPrefix("AppleHPMDeviceHAL")
    }

    private static func hpmControllerUUID(for service: io_service_t) -> String? {
        var current = service
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<12 {
            let cls = objectClassName(current)
            if isHPMControllerClass(cls) {
                return nonEmptyString(readProperty(current, key: "UUID"))
            }
            var parent: io_service_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return nil
    }

    private static func normalizeUUID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.replacingOccurrences(of: "-", with: "").lowercased()
        return cleaned.count == 32 ? cleaned : nil
    }

    private static func parentPortKey(service: io_service_t) -> String {
        let type = intValue(readProperty(service, key: "ParentBuiltInPortType"))
            ?? intValue(readProperty(service, key: "ParentPortType"))
            ?? 0
        let number = intValue(readProperty(service, key: "ParentBuiltInPortNumber"))
            ?? intValue(readProperty(service, key: "ParentPortNumber"))
            ?? Int(((readProperty(service, key: "Priority") as? NSNumber)?.uint64Value ?? 0) & 0xFF)
        return "\(type)/\(number)"
    }

    private static func friendlyPortName(serviceName: String, portKind: USBCablePortKind, portNumber: Int) -> String {
        switch portKind {
        case .magSafe:
            return "MagSafe 3"
        case .usbC:
            if portNumber > 0 {
                return "USB-C Port \(portNumber)"
            }
            if let parsed = parsePortNumber(from: serviceName) {
                return "USB-C Port \(parsed)"
            }
            return serviceName.replacingOccurrences(of: "Port-", with: "")
        }
    }

    private static func parsePortNumber(from serviceName: String) -> Int? {
        guard let atIndex = serviceName.lastIndex(of: "@") else { return nil }
        return Int(serviceName[serviceName.index(after: atIndex)...])
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        return (value as? NSNumber)?.boolValue
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringArrayValue(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func hexStringValue(_ value: Any?) -> String? {
        guard let data = value as? Data, !data.isEmpty else { return nil }
        return data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func uniquePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0).inserted }
    }
}

// MARK: - Read-Only AppleSMC Power Sensor Client

/// Lightweight, strictly read-only AppleSMC client for live per-port voltage/current (`D1..D4`)
/// and system DC-in power (`VD0R`/`ID0R`/`PDTR`). Degrades cleanly when unavailable.
private final class ReadOnlySMCPowerClient: @unchecked Sendable {
    struct PortPowerChannel {
        let channel: Int
        let uuid: String
        let present: Bool
        let volts: Double
        let amps: Double
    }

    struct PortContract {
        let channel: Int
        let uuid: String
        let powerMW: Int
        let voltageMV: Int
        let currentMA: Int
    }

    struct SystemDCIn {
        let watts: Double
        let volts: Double?
        let amps: Double?
    }

    private var connection: io_connect_t = 0
    private let lock = NSRecursiveLock()

    deinit {
        close()
    }

    @discardableResult
    func open() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if connection != 0 { return true }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let status = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard status == kIOReturnSuccess else { return false }
        connection = conn
        return true
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    func readPortPowerChannels() -> [PortPowerChannel] {
        lock.lock()
        defer { lock.unlock() }
        guard open() else { return [] }

        var channels: [PortPowerChannel] = []
        for idx in 1...4 {
            guard let uuid = readUUID("D\(idx)UI") else { continue }
            let volts = Double(readFloat("D\(idx)JV") ?? 0)
            let amps = Double(readFloat("D\(idx)JI") ?? 0)
            let present = (readUInt8("D\(idx)PR") ?? 0) >= 1
            channels.append(
                PortPowerChannel(
                    channel: idx,
                    uuid: uuid,
                    present: present,
                    volts: max(0, volts),
                    amps: max(0, amps)
                )
            )
        }
        return channels
    }

    func readPortContracts() -> [PortContract] {
        lock.lock()
        defer { lock.unlock() }
        guard open() else { return [] }

        var contracts: [PortContract] = []
        for idx in 1...4 {
            guard let uuid = readUUID("D\(idx)UI") else { continue }
            let powerMW = readBigEndianInt("D\(idx)MP") ?? 0
            guard powerMW > 0 else { continue }
            let voltageMV = readBigEndianInt("D\(idx)MV") ?? 0
            let currentMA = readBigEndianInt("D\(idx)MI") ?? 0
            contracts.append(
                PortContract(
                    channel: idx,
                    uuid: uuid,
                    powerMW: powerMW,
                    voltageMV: voltageMV,
                    currentMA: currentMA
                )
            )
        }
        return contracts
    }

    func readSystemDCIn() -> SystemDCIn? {
        lock.lock()
        defer { lock.unlock() }
        guard open() else { return nil }

        let volts = readFloat("VD0R").map(Double.init)
        let amps = readFloat("ID0R").map(Double.init)
        let pdtr = readFloat("PDTR").map(Double.init)

        let watts: Double
        if let pdtr, pdtr > 0.1, pdtr < 500.0 {
            watts = pdtr
        } else if let v = volts, let a = amps, v > 0.1, a > 0.01 {
            watts = v * a
        } else {
            return nil
        }

        return SystemDCIn(
            watts: watts,
            volts: volts.flatMap { $0 > 0.1 ? $0 : nil },
            amps: amps.flatMap { $0 > 0.01 ? $0 : nil }
        )
    }

    func readBatteryPowerMW() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard open() else { return nil }
        guard let watts = readFloat("PPBR"), watts >= 0, watts < 200 else { return nil }
        return Int((Double(watts) * 1000.0).rounded())
    }

    // MARK: - Low-Level SMC Reads

    private func readFloat(_ key: String) -> Float? {
        guard let bytes = readKey(key), bytes.count >= 4 else { return nil }
        let bits = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let value = Float(bitPattern: bits)
        return value.isFinite ? value : nil
    }

    private func readBigEndianInt(_ key: String) -> Int? {
        guard let bytes = readKey(key), !bytes.isEmpty, bytes.count <= 8 else { return nil }
        return bytes.reduce(0) { ($0 << 8) | Int($1) }
    }

    private func readUInt8(_ key: String) -> UInt8? {
        readKey(key)?.first
    }

    private func readUUID(_ key: String) -> String? {
        guard let bytes = readKey(key), bytes.count == 16, bytes.contains(where: { $0 != 0 }) else {
            return nil
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func readKey(_ key: String) -> [UInt8]? {
        guard connection != 0,
              let infoRequest = SMCPacket.makeKeyInfoRequest(key: key),
              let infoResponse = callSMC(infoRequest),
              infoResponse.dataSize > 0,
              let readRequest = SMCPacket.makeReadRequest(key: key, dataSize: infoResponse.dataSize),
              let readResponse = callSMC(readRequest)
        else {
            return nil
        }
        return readResponse.payloadBytes(count: Int(infoResponse.dataSize))
    }

    private func callSMC(_ request: SMCPacket) -> SMCPacket? {
        let input = request.buffer
        var output = Array<UInt8>(repeating: 0, count: SMCPacket.size)
        var outputSize = SMCPacket.size

        let kr: kern_return_t = input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                IOConnectCallStructMethod(
                    connection,
                    UInt32(SMCPacket.Selector.handleYPCEvent.rawValue),
                    inBuf.baseAddress,
                    SMCPacket.size,
                    outBuf.baseAddress,
                    &outputSize
                )
            }
        }

        guard kr == kIOReturnSuccess else { return nil }
        let response = SMCPacket(buffer: output)
        guard response.result == SMCPacket.ResultCode.success.rawValue else { return nil }
        return response
    }
}
