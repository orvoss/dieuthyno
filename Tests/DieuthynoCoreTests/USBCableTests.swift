import Foundation
import XCTest
@testable import DieuthynoCore

final class USBCableTests: XCTestCase {
    // MARK: - VDO Decoding

    func testDecodeLittleEndianVDOData() {
        let bytes = Data([0xAC, 0x05, 0x00, 0x18])
        XCTAssertEqual(USBPDCableVDODecoder.decodeVDO(fromLittleEndianData: bytes), 0x1800_05AC)
        XCTAssertNil(USBPDCableVDODecoder.decodeVDO(fromLittleEndianData: Data([0x01, 0x02, 0x03])))
    }

    func testDecodePassive240WEPRUSB4Gen4Cable() throws {
        // ID Header: UFP = passiveCable (3 << 27), VID = Apple (0x05AC)
        let idHeaderWord: UInt32 = (3 << 27) | 0x05AC
        // Cert Stat VDO: XID non-zero
        let certStatWord: UInt32 = 0x0001_2345
        // Product VDO
        let productWord: UInt32 = 0x7204_0100
        // Passive Cable VDO:
        // - speed = 4 (USB4 Gen 4, 80 Gbps) -> bits 2..0 = 4
        // - current = 2 (5A) -> bits 6..5 = 2 << 5
        // - maxV = 3 (50V insulation -> clamped to 48V EPR -> 240W) -> bits 10..9 = 3 << 9
        // - termination = 1 (VCONN required) -> bits 12..11 = 1 << 11
        // - latency = 1 (~10ns) -> bits 16..13 = 1 << 13
        // - EPR capable = 1 -> bit 17 = 1 << 17
        // - plug = 2 (Type-C) -> bits 19..18 = 2 << 18
        // - VDO version = 0 -> bits 23..21 = 0
        var cableWord: UInt32 = 4
        cableWord |= (2 << 5)
        cableWord |= (3 << 9)
        cableWord |= (1 << 11)
        cableWord |= (1 << 13)
        cableWord |= (1 << 17)
        cableWord |= (2 << 18)

        let identity = USBCableIdentity.from(
            vendorID: 0x05AC,
            productID: 0x7204,
            specRevision: 3,
            rawVDOs: [idHeaderWord, certStatWord, productWord, cableWord]
        )

        XCTAssertEqual(identity.vendorName, "Apple")
        XCTAssertTrue(identity.isUSBIFCertified)
        XCTAssertTrue(identity.trustWarnings.isEmpty)

        let vdo = try XCTUnwrap(identity.cableVDO)
        XCTAssertEqual(vdo.speed, .usb4Gen4)
        XCTAssertEqual(vdo.current, .fiveAmp)
        XCTAssertEqual(vdo.maxVoltageVolts, 50)
        // Must clamp 50V insulation rating to 48V deliverable EPR ceiling -> 240W, never 250W.
        XCTAssertEqual(vdo.maxWatts, 240)
        XCTAssertTrue(vdo.eprCapable)
        XCTAssertFalse(vdo.isActive)
        XCTAssertEqual(vdo.plugType, .typeC)
        XCTAssertEqual(vdo.latencyNanoseconds, 10)
    }

    func testDecodeActiveOpticalCableWithVDO2() throws {
        // ID Header: UFP = activeCable (4 << 27), VID = CalDigit (0x2188)
        let idHeaderWord: UInt32 = (4 << 27) | 0x2188
        // Active Cable VDO1:
        // - speed = 3 (USB4 Gen 3, 40 Gbps)
        // - SOP'' present = 1 (bit 3)
        // - VBUS through = 1 (bit 4)
        // - current = 2 (5A -> bits 6..5 = 2)
        // - maxV = 0 (20V -> 100W)
        // - termination = 3 (both ends active -> bits 12..11 = 3)
        // - latency = 9 (1000ns optical -> bits 16..13 = 9)
        // - plug = 2 (Type-C -> bits 19..18 = 2)
        // - VDO version = 3 (v1.3 -> bits 23..21 = 3)
        var cableVDO1: UInt32 = 3
        cableVDO1 |= (1 << 3)
        cableVDO1 |= (1 << 4)
        cableVDO1 |= (2 << 5)
        cableVDO1 |= (3 << 11)
        cableVDO1 |= (9 << 13)
        cableVDO1 |= (2 << 18)
        cableVDO1 |= (3 << 21)

        // Active Cable VDO2:
        // - maxOperatingTemp = 55 (bits 31..24)
        // - shutdownTemp = 75 (bits 23..16)
        // - optical = 1 (bit 10)
        // - retimer = 1 (bit 9)
        // - USB4 supported = 0 (bit 8, inverted!)
        // - USB2 NOT supported = 1 (bit 5, inverted!)
        // - USB3.2 supported = 0 (bit 4, inverted!)
        // - 2 lanes = 1 (bit 3)
        // - Gen2+ = 1 (bit 0)
        var cableVDO2: UInt32 = (55 << 24)
        cableVDO2 |= (75 << 16)
        cableVDO2 |= (1 << 10)
        cableVDO2 |= (1 << 9)
        cableVDO2 |= (1 << 5)
        cableVDO2 |= (1 << 3)
        cableVDO2 |= 1

        let identity = USBCableIdentity.from(
            vendorID: 0x2188,
            productID: 0x1001,
            specRevision: 3,
            rawVDOs: [idHeaderWord, 0, 0, cableVDO1, cableVDO2]
        )

        XCTAssertEqual(identity.vendorName, "CalDigit")
        XCTAssertTrue(identity.trustWarnings.isEmpty)

        let vdo = try XCTUnwrap(identity.cableVDO)
        XCTAssertTrue(vdo.isActive)
        XCTAssertTrue(vdo.vbusThroughCable)
        XCTAssertEqual(vdo.maxWatts, 100)
        XCTAssertEqual(vdo.latencyNanoseconds, 1000)

        let vdo2 = try XCTUnwrap(identity.activeVDO2)
        XCTAssertTrue(vdo2.isOptical)
        XCTAssertTrue(vdo2.isRetimer)
        XCTAssertTrue(vdo2.usb4Supported)
        XCTAssertTrue(vdo2.usb32Supported)
        XCTAssertFalse(vdo2.usb2Supported)
        XCTAssertTrue(vdo2.twoLanesSupported)
        XCTAssertEqual(vdo2.maxOperatingTempC, 55)
        XCTAssertEqual(vdo2.shutdownTempC, 75)
    }

    func testTrustWarningsFlagSpecContradictions() {
        // Passive cable with VID 0x0000, EPR bit set with 20V maxV, reserved speed 7,
        // latency 0 (invalid), active termination 0b11, and SOP'' bit set.
        let idHeaderWord: UInt32 = (3 << 27) | 0x0000
        var suspectCableVDO: UInt32 = 7
        suspectCableVDO |= (1 << 3)
        suspectCableVDO |= (1 << 5)
        suspectCableVDO |= (0 << 9)
        suspectCableVDO |= (3 << 11)
        suspectCableVDO |= (0 << 13)
        suspectCableVDO |= (1 << 17)
        suspectCableVDO |= (2 << 18)
        suspectCableVDO |= (2 << 21)

        let identity = USBCableIdentity.from(
            vendorID: 0x0000,
            productID: 0x0000,
            rawVDOs: [idHeaderWord, 0, 0, suspectCableVDO]
        )

        let warnings = identity.trustWarnings
        XCTAssertTrue(warnings.contains(.unregisteredVendorID))
        XCTAssertTrue(warnings.contains(.reservedSpeedEncoding(7)))
        XCTAssertTrue(warnings.contains(.reservedLatencyEncoding(0)))
        XCTAssertTrue(warnings.contains(.invalidVDOVersion(2)))
        XCTAssertTrue(warnings.contains(.invalidCableTermination(3)))
        XCTAssertTrue(warnings.contains(.eprClaimedWithLowMaxVoltage))
        XCTAssertTrue(warnings.contains(.activeLayoutBitOnPassiveCable))
    }

    func testVCONNPoweredDeviceIsNotDecodedAsCable() {
        // UFP = 6 (VPD)
        let idHeaderWord: UInt32 = (6 << 27) | 0x05AC
        let identity = USBCableIdentity.from(
            vendorID: 0x05AC,
            productID: 0x0001,
            rawVDOs: [idHeaderWord, 0, 0, 0x1234_5678]
        )
        XCTAssertTrue(identity.idHeader?.isVCONNPoweredDevice == true)
        XCTAssertNil(identity.cableVDO)
    }

    // MARK: - Bottleneck & Fault Diagnostics

    func testChargingBottleneckCableLimitingHighWattageCharger() {
        // 3A / 60W USB 2.0 passive cable on a 140W adapter negotiated down to 60W.
        let cableVDO = USBCableVDO(
            speed: .usb20,
            current: .threeAmp,
            maxVoltageVolts: 20,
            maxWatts: 60,
            isActive: false,
            eprCapable: false,
            plugType: .typeC,
            vbusThroughCable: false,
            latencyNanoseconds: 20,
            vdoVersionRaw: 0,
            cableTerminationRaw: 0,
            latencyRaw: 2,
            sopDoubleControllerPresent: false,
            warnings: []
        )
        let port = USBCablePortInfo(
            id: "Port-USB-C@1",
            serviceName: "Port-USB-C@1",
            displayName: "USB-C Port 1",
            portKind: .usbC,
            portNumber: 1,
            isConnected: true,
            cableIdentity: USBCableIdentity(vendorID: 0x291A, productID: 0x0001, cableVDO: cableVDO),
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 3_000),
            offeredProfiles: [
                USBPDPowerProfile(voltageMillivolts: 5_000, maxCurrentMilliamps: 3_000),
                USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 3_000),
                USBPDPowerProfile(voltageMillivolts: 28_000, maxCurrentMilliamps: 5_000)
            ],
            livePower: USBCableLivePower(watts: 56.4, voltageVolts: 19.9, currentAmps: 2.83, source: .smcPortChannel)
        )
        let systemPower = USBCableSystemPowerSummary(
            hasBattery: true,
            chargePercent: 45,
            isPluggedIn: true,
            isCharging: true,
            dcInWatts: 56.4,
            adapterRatedWatts: 140
        )

        let verdict = USBCableDiagnostics.verdict(for: port, systemPower: systemPower)
        XCTAssertEqual(verdict.severity, .warning)
        XCTAssertTrue(verdict.headline.localizedCaseInsensitiveContains("Cable is limiting"))
    }

    func testChargingBottleneckChargerLimiting100WCable() {
        let cableVDO = USBCableVDO(
            speed: .usb4Gen3,
            current: .fiveAmp,
            maxVoltageVolts: 20,
            maxWatts: 100,
            isActive: false,
            eprCapable: false,
            plugType: .typeC,
            vbusThroughCable: false,
            latencyNanoseconds: 10,
            vdoVersionRaw: 0,
            cableTerminationRaw: 1,
            latencyRaw: 1,
            sopDoubleControllerPresent: false,
            warnings: []
        )
        let port = USBCablePortInfo(
            id: "Port-USB-C@2",
            serviceName: "Port-USB-C@2",
            displayName: "USB-C Port 2",
            portKind: .usbC,
            portNumber: 2,
            isConnected: true,
            cableIdentity: USBCableIdentity(vendorID: 0x05AC, productID: 0x7201, cableVDO: cableVDO),
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 15_000, maxCurrentMilliamps: 2_000)
        )
        let systemPower = USBCableSystemPowerSummary(
            hasBattery: true,
            chargePercent: 52,
            isPluggedIn: true,
            isCharging: true,
            adapterRatedWatts: 30
        )

        let verdict = USBCableDiagnostics.verdict(for: port, systemPower: systemPower)
        XCTAssertEqual(verdict.severity, .warning)
        XCTAssertTrue(verdict.headline.localizedCaseInsensitiveContains("Charger is limiting"))
    }

    func testOvercurrentAndLiquidFaultsTakePrecedence() {
        let overcurrentPort = USBCablePortInfo(
            id: "Port-USB-C@1",
            serviceName: "Port-USB-C@1",
            displayName: "USB-C Port 1",
            portKind: .usbC,
            portNumber: 1,
            isConnected: true,
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 5_000),
            overcurrentCount: 2
        )
        let overcurrentVerdict = USBCableDiagnostics.verdict(for: overcurrentPort, systemPower: .empty)
        XCTAssertEqual(overcurrentVerdict.severity, .fault)
        XCTAssertTrue(overcurrentVerdict.headline.localizedCaseInsensitiveContains("Overcurrent"))

        let liquidPort = USBCablePortInfo(
            id: "Port-USB-C@2",
            serviceName: "Port-USB-C@2",
            displayName: "USB-C Port 2",
            portKind: .usbC,
            portNumber: 2,
            isConnected: true,
            ldcmState: "Wet"
        )
        let liquidVerdict = USBCableDiagnostics.verdict(for: liquidPort, systemPower: .empty)
        XCTAssertEqual(liquidVerdict.severity, .fault)
        XCTAssertTrue(liquidVerdict.headline.localizedCaseInsensitiveContains("Liquid"))
    }

    // MARK: - Formatting, Menu Bar & Report

    func testMenuBarTitlesAndPlainTextReport() {
        let cableVDO = USBCableVDO(
            speed: .usb4Gen3,
            current: .fiveAmp,
            maxVoltageVolts: 20,
            maxWatts: 100,
            isActive: false,
            eprCapable: false,
            plugType: .typeC,
            vbusThroughCable: false,
            latencyNanoseconds: 10,
            vdoVersionRaw: 0,
            cableTerminationRaw: 1,
            latencyRaw: 1,
            sopDoubleControllerPresent: false,
            warnings: []
        )
        let port = USBCablePortInfo(
            id: "Port-USB-C@1",
            serviceName: "Port-USB-C@1",
            displayName: "USB-C Port 1",
            portKind: .usbC,
            portNumber: 1,
            isConnected: true,
            cableIdentity: USBCableIdentity(vendorID: 0x05AC, productID: 0x7201, specRevision: 3, certXID: 0x1234, cableVDO: cableVDO),
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 4_800),
            offeredProfiles: [
                USBPDPowerProfile(voltageMillivolts: 5_000, maxCurrentMilliamps: 3_000),
                USBPDPowerProfile(voltageMillivolts: 9_000, maxCurrentMilliamps: 3_000),
                USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 4_800)
            ],
            livePower: USBCableLivePower(watts: 94.2, voltageVolts: 20.0, currentAmps: 4.71, source: .smcPortChannel)
        )
        let snapshot = USBCableSnapshot(
            isAppleSilicon: true,
            ports: [port],
            systemPower: USBCableSystemPowerSummary(
                hasBattery: true,
                chargePercent: 64,
                isPluggedIn: true,
                isCharging: true,
                dcInWatts: 94.2,
                dcInVolts: 20.0,
                dcInAmps: 4.71,
                dcInSource: .smcSystemDCIn,
                adapterRatedWatts: 96,
                smcAvailable: true
            )
        )

        XCTAssertEqual(USBCableDiagnostics.menuBarTitle(snapshot: snapshot, style: .powerWatts), "94W")
        XCTAssertEqual(USBCableDiagnostics.menuBarTitle(snapshot: snapshot, style: .powerAndSpeed), "94W · 40G")
        XCTAssertEqual(USBCableDiagnostics.menuBarTitle(snapshot: snapshot, style: .connectedCount), "1")
        XCTAssertNil(USBCableDiagnostics.menuBarTitle(snapshot: snapshot, style: .iconOnly))
        // Battery readout is drawn as a glyph, so no text title on a Mac with a battery.
        XCTAssertNil(USBCableDiagnostics.menuBarTitle(snapshot: snapshot, style: .batteryPercent))
        let desktopSnapshot = USBCableSnapshot(
            isAppleSilicon: true,
            ports: [port],
            systemPower: USBCableSystemPowerSummary(hasBattery: false, isPluggedIn: true, isCharging: false)
        )
        XCTAssertEqual(USBCableDiagnostics.menuBarTitle(snapshot: desktopSnapshot, style: .batteryPercent), "94W")

        XCTAssertEqual(USBCableDiagnostics.formatPDOList(port.offeredProfiles), "5V / 9V / 20V")

        let report = USBCableDiagnostics.plainTextReport(for: snapshot)
        XCTAssertTrue(report.contains("USB-C Port 1"))
        XCTAssertTrue(report.contains("94.2W"))
        XCTAssertTrue(report.contains("Apple"))
        XCTAssertTrue(report.contains("5V / 9V / 20V"))
    }

    func testUnpluggedMacBookNeverReportsStaleChargerOrLivePower() {
        // Even if a port model carries a stale contract or disconnected state while on battery,
        // activeChargingPort, primaryLivePowerWatts, and statusLine must not report a charger.
        let disconnectedPort = USBCablePortInfo(
            id: "Port-USB-C@1",
            serviceName: "Port-USB-C@1",
            displayName: "USB-C Port 1",
            portKind: .usbC,
            portNumber: 1,
            isConnected: false,
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 5_000)
        )
        XCTAssertFalse(disconnectedPort.isChargingInput)

        let connectedDataOnlyPort = USBCablePortInfo(
            id: "Port-USB-C@2",
            serviceName: "Port-USB-C@2",
            displayName: "USB-C Port 2",
            portKind: .usbC,
            portNumber: 2,
            isConnected: true,
            negotiatedPower: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 5_000)
        )
        let onBatterySnapshot = USBCableSnapshot(
            isAppleSilicon: true,
            ports: [disconnectedPort, connectedDataOnlyPort],
            systemPower: USBCableSystemPowerSummary(
                hasBattery: true,
                chargePercent: 72,
                isPluggedIn: false,
                isCharging: false
            )
        )

        XCTAssertNil(onBatterySnapshot.activeChargingPort)
        XCTAssertNil(onBatterySnapshot.primaryLivePowerWatts)
        XCTAssertNil(USBCableDiagnostics.menuBarTitle(snapshot: onBatterySnapshot, style: .powerWatts))
        XCTAssertFalse(USBCableDiagnostics.statusLine(for: onBatterySnapshot).contains("W in"))
    }

    // MARK: - Port Key Resolution

    func testParentPortKeyRejectsPriorityOnlyServices() {
        // A service with no explicit parent port type / number must never resolve to "0/1" from `Priority = 1`,
        // which would collide with USB-C Port 1.
        XCTAssertNil(USBCablePortAssembly.resolveParentPortKey(portType: nil, portNumber: nil, priority: 1))
        XCTAssertNil(USBCablePortAssembly.resolveParentPortKey(portType: nil, portNumber: nil, priority: nil))
        XCTAssertNil(USBCablePortAssembly.resolveParentPortKey(portType: nil, portNumber: nil, priority: 0x1_02))
    }

    func testParentPortKeyAcceptsExplicitTypeOrNumber() {
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: 2, portNumber: 3), "2/3")
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: 2, portNumber: 3, priority: 9), "2/3")

        // Explicit number only: type defaults to 0, `Priority` is ignored.
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: nil, portNumber: 2, priority: 1), "0/2")

        // Explicit type only: `Priority` low byte supplies the number, otherwise 0.
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: 17, portNumber: nil), "17/0")
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: 17, portNumber: nil, priority: 2), "17/2")
        XCTAssertEqual(USBCablePortAssembly.resolveParentPortKey(portType: 17, portNumber: nil, priority: 0x1_03), "17/3")
    }

    func testPortKeyMatchingPrefersUUIDThenFallsBackToPortKey() {
        // Both UUIDs present: they decide, even if the port keys agree.
        XCTAssertTrue(USBCablePortAssembly.matches(
            candidateUUID: "aa", candidatePortKey: "2/9", portUUID: "aa", portKey: "2/1"
        ))
        XCTAssertFalse(USBCablePortAssembly.matches(
            candidateUUID: "aa", candidatePortKey: "2/1", portUUID: "bb", portKey: "2/1"
        ))
        // Missing UUID on either side: use the parent port key.
        XCTAssertTrue(USBCablePortAssembly.matches(
            candidateUUID: nil, candidatePortKey: "2/1", portUUID: "bb", portKey: "2/1"
        ))
        XCTAssertFalse(USBCablePortAssembly.matches(
            candidateUUID: "aa", candidatePortKey: "2/2", portUUID: nil, portKey: "2/1"
        ))
        // Nothing to compare.
        XCTAssertFalse(USBCablePortAssembly.matches(
            candidateUUID: nil, candidatePortKey: nil, portUUID: "bb", portKey: "2/1"
        ))
    }

    func testPriorityOnlyPowerSourceNeverMatchesPortWithMissingPortType() {
        // Port controllers that omit `PortType` get type code 0, i.e. port key "0/1" for Port 1.
        let port = makeRawPort(name: "Port-USB-C@1", number: 1, typeCode: 0, active: true, uuid: nil)
        let priorityKey = USBCablePortAssembly.resolveParentPortKey(portType: nil, portNumber: nil, priority: 1)
        let stray = USBCablePowerSourceCandidate(
            portKey: priorityKey,
            normalizedUUID: nil,
            winning: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 3_000),
            options: []
        )
        XCTAssertFalse(USBCablePortAssembly.matches(stray, port: port))

        let assembled = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 1",
            isSystemPluggedIn: true,
            powerSources: [stray],
            smcChannels: [],
            smcContracts: [],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(),
            attachedDeviceNames: []
        )
        XCTAssertNil(assembled.negotiatedPower)
        XCTAssertTrue(assembled.offeredProfiles.isEmpty)
    }

    // MARK: - Idle Port Filtering

    func testSecondaryScanOnlySkippedWhenEveryPortExplicitlyIdle() {
        XCTAssertFalse(USBCablePortAssembly.requiresSecondaryScan(connectionStates: []))
        XCTAssertFalse(USBCablePortAssembly.requiresSecondaryScan(connectionStates: [false, false]))
        XCTAssertTrue(USBCablePortAssembly.requiresSecondaryScan(connectionStates: [false, true]))
        XCTAssertTrue(USBCablePortAssembly.requiresSecondaryScan(connectionStates: [true]))
        // A port that does not report `ConnectionActive` could still be attached.
        XCTAssertTrue(USBCablePortAssembly.requiresSecondaryScan(connectionStates: [false, nil]))
    }

    func testIdlePortIgnoresStaleChargerSMCAndTransportMetadata() {
        let uuid = String(repeating: "ab", count: 16)
        let port = makeRawPort(
            name: "Port-USB-C@1",
            number: 1,
            active: false,
            uuid: uuid,
            transports: ["USB3"],
            overcurrentCount: 4,
            connectionCount: 7,
            plugEventCount: 9,
            firmwareVersion: "01 02",
            ldcmState: "Idle"
        )
        let staleSource = USBCablePowerSourceCandidate(
            portKey: port.portKey,
            normalizedUUID: uuid,
            winning: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 5_000),
            options: [USBPDPowerProfile(voltageMillivolts: 5_000, maxCurrentMilliamps: 3_000)]
        )
        let staleChannel = USBCableSMCPortChannel(channel: 1, uuid: uuid, present: true, volts: 20, amps: 3)
        let staleContract = USBCableSMCPortContract(
            channel: 1, uuid: uuid, powerMW: 100_000, voltageMV: 20_000, currentMA: 5_000
        )

        let info = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 1",
            isSystemPluggedIn: true,
            powerSources: [staleSource],
            smcChannels: [staleChannel],
            smcContracts: [staleContract],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(activeTransports: ["USB3"], usb3MaxGbps: 10),
            attachedDeviceNames: ["Stale SSD"]
        )

        XCTAssertFalse(info.isConnected)
        XCTAssertNil(info.negotiatedPower)
        XCTAssertNil(info.livePower)
        XCTAssertTrue(info.offeredProfiles.isEmpty)
        XCTAssertTrue(info.connectedDeviceNames.isEmpty)
        XCTAssertEqual(info.transport, USBCableTransportInfo())
        XCTAssertFalse(info.isChargingInput)

        // Counters and firmware still come from the controller.
        XCTAssertEqual(info.overcurrentCount, 4)
        XCTAssertEqual(info.connectionCount, 7)
        XCTAssertEqual(info.plugEventCount, 9)
        XCTAssertEqual(info.firmwareVersion, "01 02")
        XCTAssertEqual(info.ldcmState, "Idle")
        XCTAssertEqual(info, USBCablePortAssembly.idlePort(raw: port, displayName: "USB-C Port 1"))
    }

    // MARK: - Active Port Assembly

    func testActivePortAttributesMatchingPowerSourceAndLiveSMCChannel() throws {
        let uuid = String(repeating: "01", count: 16)
        let otherUUID = String(repeating: "02", count: 16)
        let port = makeRawPort(name: "Port-USB-C@2", number: 2, active: true, uuid: uuid)

        let winning = USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 3_000)
        let offered = [
            winning,
            USBPDPowerProfile(voltageMillivolts: 9_000, maxCurrentMilliamps: 3_000)
        ]
        let sources = [
            USBCablePowerSourceCandidate(portKey: nil, normalizedUUID: otherUUID, winning: USBPDPowerProfile(voltageMillivolts: 5_000, maxCurrentMilliamps: 500), options: []),
            USBCablePowerSourceCandidate(portKey: nil, normalizedUUID: uuid, winning: winning, options: offered)
        ]
        let channels = [
            USBCableSMCPortChannel(channel: 1, uuid: otherUUID, present: true, volts: 5, amps: 0.5),
            USBCableSMCPortChannel(channel: 2, uuid: uuid, present: true, volts: 20.1, amps: 2.5)
        ]

        let info = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 2",
            isSystemPluggedIn: true,
            powerSources: sources,
            smcChannels: channels,
            smcContracts: [],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(),
            attachedDeviceNames: []
        )

        XCTAssertTrue(info.isConnected)
        XCTAssertEqual(info.negotiatedPower, winning)
        XCTAssertEqual(info.offeredProfiles, offered)
        let live = try XCTUnwrap(info.livePower)
        XCTAssertEqual(live.source, .smcPortChannel)
        XCTAssertEqual(live.watts, 20.1 * 2.5, accuracy: 0.0001)
        XCTAssertEqual(live.voltageVolts ?? 0, 20.1, accuracy: 0.0001)
        XCTAssertEqual(live.currentAmps ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertTrue(info.isChargingInput)
    }

    func testSMCContractSynthesizesNegotiatedPowerWhenNoPowerSourceExists() throws {
        let uuid = String(repeating: "03", count: 16)
        let port = makeRawPort(name: "Port-USB-C@1", number: 1, active: true, uuid: uuid)
        let contract = USBCableSMCPortContract(
            channel: 1, uuid: uuid, powerMW: 60_000, voltageMV: 20_000, currentMA: 3_000
        )

        let info = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 1",
            isSystemPluggedIn: true,
            powerSources: [],
            smcChannels: [],
            smcContracts: [contract],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(),
            attachedDeviceNames: []
        )

        let negotiated = try XCTUnwrap(info.negotiatedPower)
        XCTAssertEqual(negotiated.voltageMillivolts, 20_000)
        XCTAssertEqual(negotiated.maxCurrentMilliamps, 3_000)
        XCTAssertEqual(negotiated.maxPowerMilliwatts, 60_000)
        XCTAssertTrue(negotiated.isFixedSupply)
        XCTAssertTrue(info.offeredProfiles.isEmpty)
        XCTAssertNil(info.livePower)
        XCTAssertTrue(info.isConnected)
    }

    func testPowerSourceWinsOverSMCContract() {
        let uuid = String(repeating: "04", count: 16)
        let port = makeRawPort(name: "Port-USB-C@1", number: 1, active: true, uuid: uuid)
        let winning = USBPDPowerProfile(voltageMillivolts: 15_000, maxCurrentMilliamps: 3_000)

        let info = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 1",
            isSystemPluggedIn: true,
            powerSources: [USBCablePowerSourceCandidate(portKey: nil, normalizedUUID: uuid, winning: winning, options: [])],
            smcChannels: [],
            smcContracts: [USBCableSMCPortContract(channel: 1, uuid: uuid, powerMW: 100_000, voltageMV: 20_000, currentMA: 5_000)],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(),
            attachedDeviceNames: []
        )
        XCTAssertEqual(info.negotiatedPower, winning)
    }

    func testSMCEdgeCasesProduceNoContractOrLivePower() {
        let uuid = String(repeating: "05", count: 16)

        func assemble(
            channels: [USBCableSMCPortChannel],
            contracts: [USBCableSMCPortContract],
            uuid portUUID: String? = uuid
        ) -> USBCablePortInfo {
            let raw = makeRawPort(name: "Port-USB-C@1", number: 1, active: true, uuid: portUUID)
            return USBCablePortAssembly.assemblePort(
                raw: raw,
                displayName: "USB-C Port 1",
                isSystemPluggedIn: true,
                powerSources: [],
                smcChannels: channels,
                smcContracts: contracts,
                cableIdentity: nil,
                partnerIdentity: nil,
                transport: USBCableTransportInfo(),
                attachedDeviceNames: []
            )
        }

        // Zero-power contract is ignored.
        let zeroContract = USBCableSMCPortContract(channel: 1, uuid: uuid, powerMW: 0, voltageMV: 20_000, currentMA: 3_000)
        XCTAssertNil(assemble(channels: [], contracts: [zeroContract]).negotiatedPower)

        // Channel readings below the noise floor do not become live power.
        let lowVolts = USBCableSMCPortChannel(channel: 1, uuid: uuid, present: true, volts: 0.4, amps: 3)
        let lowAmps = USBCableSMCPortChannel(channel: 1, uuid: uuid, present: true, volts: 20, amps: 0.01)
        let notPresent = USBCableSMCPortChannel(channel: 1, uuid: uuid, present: false, volts: 20, amps: 3)
        XCTAssertNil(assemble(channels: [lowVolts], contracts: []).livePower)
        XCTAssertNil(assemble(channels: [lowAmps], contracts: []).livePower)
        XCTAssertNil(assemble(channels: [notPresent], contracts: []).livePower)

        // Channels / contracts for another port's UUID are not attributed.
        let foreign = String(repeating: "ff", count: 16)
        let foreignChannel = USBCableSMCPortChannel(channel: 2, uuid: foreign, present: true, volts: 20, amps: 3)
        let foreignContract = USBCableSMCPortContract(channel: 2, uuid: foreign, powerMW: 60_000, voltageMV: 20_000, currentMA: 3_000)
        let foreignResult = assemble(channels: [foreignChannel], contracts: [foreignContract])
        XCTAssertNil(foreignResult.livePower)
        XCTAssertNil(foreignResult.negotiatedPower)

        // A port without a controller UUID can never match SMC channels.
        let matching = USBCableSMCPortChannel(channel: 1, uuid: uuid, present: true, volts: 20, amps: 3)
        let matchingContract = USBCableSMCPortContract(channel: 1, uuid: uuid, powerMW: 60_000, voltageMV: 20_000, currentMA: 3_000)
        let noUUIDResult = assemble(channels: [matching], contracts: [matchingContract], uuid: nil)
        XCTAssertNil(noUUIDResult.livePower)
        XCTAssertNil(noUUIDResult.negotiatedPower)
    }

    func testChargerAndSMCDataIgnoredWhileSystemIsOnBattery() {
        let uuid = String(repeating: "06", count: 16)
        let port = makeRawPort(name: "Port-USB-C@1", number: 1, active: true, uuid: uuid)

        let info = USBCablePortAssembly.assemblePort(
            raw: port,
            displayName: "USB-C Port 1",
            isSystemPluggedIn: false,
            powerSources: [USBCablePowerSourceCandidate(
                portKey: nil,
                normalizedUUID: uuid,
                winning: USBPDPowerProfile(voltageMillivolts: 20_000, maxCurrentMilliamps: 3_000),
                options: [USBPDPowerProfile(voltageMillivolts: 9_000, maxCurrentMilliamps: 3_000)]
            )],
            smcChannels: [USBCableSMCPortChannel(channel: 1, uuid: uuid, present: true, volts: 20, amps: 3)],
            smcContracts: [USBCableSMCPortContract(channel: 1, uuid: uuid, powerMW: 60_000, voltageMV: 20_000, currentMA: 3_000)],
            cableIdentity: nil,
            partnerIdentity: nil,
            transport: USBCableTransportInfo(),
            attachedDeviceNames: []
        )

        // The controller itself reports the port active (e.g. a data-only device).
        XCTAssertTrue(info.isConnected)
        XCTAssertNil(info.negotiatedPower)
        XCTAssertNil(info.livePower)
        XCTAssertTrue(info.offeredProfiles.isEmpty)
        XCTAssertFalse(info.isChargingInput)
    }

    func testUnknownConnectionStateInfersConnectionFromTransportsAndDevices() {
        func assemble(
            transports: [String],
            devices: [String]
        ) -> USBCablePortInfo {
            USBCablePortAssembly.assemblePort(
                raw: makeRawPort(name: "Port-USB-C@1", number: 1, active: nil, uuid: nil, transports: transports),
                displayName: "USB-C Port 1",
                isSystemPluggedIn: true,
                powerSources: [],
                smcChannels: [],
                smcContracts: [],
                cableIdentity: nil,
                partnerIdentity: nil,
                transport: USBCableTransportInfo(activeTransports: transports),
                attachedDeviceNames: devices
            )
        }

        XCTAssertFalse(assemble(transports: [], devices: []).isConnected)
        XCTAssertTrue(assemble(transports: ["USB2"], devices: []).isConnected)

        let withDevices = assemble(transports: [], devices: ["Keyboard", "Mouse", "Keyboard"])
        XCTAssertTrue(withDevices.isConnected)
        XCTAssertEqual(withDevices.connectedDeviceNames, ["Keyboard", "Mouse"])
    }

    func testPortAssemblyPreservesIdentityTransportAndControllerFields() {
        let uuid = String(repeating: "07", count: 16)
        let raw = USBCableRawPortState(
            serviceName: "Port-USB-C@3",
            portKind: .usbC,
            portTypeCode: 2,
            portNumber: 3,
            connectionActive: true,
            plugOrientation: 2,
            activeCable: true,
            opticalCable: false,
            transportsActive: ["CIO"],
            overcurrentCount: 1,
            connectionCount: 5,
            plugEventCount: 6,
            firmwareVersion: "AA BB",
            ldcmState: "Idle",
            normalizedUUID: uuid
        )
        let transport = USBCableTransportInfo(activeTransports: ["CIO"], cioLinkSpeedGbps: 40)
        let partner = USBCablePartnerIdentity(vendorID: 0x05AC, productID: 0x1234, specRevision: 3, idHeader: nil)

        let info = USBCablePortAssembly.assemblePort(
            raw: raw,
            displayName: "USB-C Port 3",
            isSystemPluggedIn: false,
            powerSources: [],
            smcChannels: [],
            smcContracts: [],
            cableIdentity: nil,
            partnerIdentity: partner,
            transport: transport,
            attachedDeviceNames: []
        )

        XCTAssertEqual(raw.portKey, "2/3")
        XCTAssertEqual(info.id, "Port-USB-C@3")
        XCTAssertEqual(info.displayName, "USB-C Port 3")
        XCTAssertEqual(info.portNumber, 3)
        XCTAssertEqual(info.plugOrientation, 2)
        XCTAssertEqual(info.controllerActiveCable, true)
        XCTAssertEqual(info.controllerOpticalCable, false)
        XCTAssertEqual(info.partnerIdentity, partner)
        XCTAssertEqual(info.transport, transport)
        XCTAssertEqual(info.overcurrentCount, 1)
        XCTAssertEqual(info.connectionCount, 5)
        XCTAssertEqual(info.plugEventCount, 6)
        XCTAssertEqual(info.firmwareVersion, "AA BB")
        XCTAssertEqual(info.ldcmState, "Idle")
    }

    // MARK: - Helpers

    private func makeRawPort(
        name: String,
        number: Int,
        typeCode: Int = 2,
        active: Bool?,
        uuid: String?,
        transports: [String] = [],
        overcurrentCount: Int = 0,
        connectionCount: Int? = nil,
        plugEventCount: Int? = nil,
        firmwareVersion: String? = nil,
        ldcmState: String? = nil
    ) -> USBCableRawPortState {
        USBCableRawPortState(
            serviceName: name,
            portKind: .usbC,
            portTypeCode: typeCode,
            portNumber: number,
            connectionActive: active,
            transportsActive: transports,
            overcurrentCount: overcurrentCount,
            connectionCount: connectionCount,
            plugEventCount: plugEventCount,
            firmwareVersion: firmwareVersion,
            ldcmState: ldcmState,
            normalizedUUID: uuid
        )
    }

    // MARK: - Configuration Persistence

    func testConfigurationCodableRoundTripAndClamping() throws {
        var config = USBCableConfiguration(
            isEnabled: true,
            hideEmptyPorts: true,
            showTechnicalDetails: true,
            showPowerSparkline: false,
            notifyOnFaults: false,
            menuBarStyle: .powerAndSpeed,
            refreshIntervalSeconds: 0.25
        )
        XCTAssertEqual(config.refreshIntervalSeconds, USBCableConfiguration.minRefreshIntervalSeconds)

        config.refreshIntervalSeconds = 99.0
        XCTAssertEqual(config.refreshIntervalSeconds, USBCableConfiguration.maxRefreshIntervalSeconds)

        config.refreshIntervalSeconds = 2.0
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(USBCableConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testReservedSpeedCodeIsNotReportedAsUSB2Cable() {
        let port = USBCablePortInfo(
            id: "Port-USB-C@1",
            serviceName: "Port-USB-C@1",
            displayName: "USB-C Port 1",
            portKind: .usbC,
            portNumber: 1,
            isConnected: true,
            cableIdentity: USBCableIdentity(
                vendorID: 0x05AC,
                productID: 0x0001,
                cableVDO: USBPDCableVDODecoder.decodeCableVDO(7, isActive: false)
            ),
            connectedDeviceNames: ["Disk"]
        )

        let verdict = USBCableDiagnostics.verdict(for: port, systemPower: .empty)
        XCTAssertEqual(verdict.headline, "Cable e-marker has unusual fields")
    }

    func testReservedDFPTypeDoesNotHidePartnerUFPRole() {
        // UFP = 2 (PDUSB peripheral), DFP = 4 (reserved).
        let header = USBPDCableVDODecoder.decodeIDHeader((2 << 27) | (4 << 23) | 0x05AC)
        let partner = USBCablePartnerIdentity(vendorID: 0x05AC, productID: 1, idHeader: header)
        XCTAssertEqual(partner.roleLabel, "USB Peripheral")
    }
}
