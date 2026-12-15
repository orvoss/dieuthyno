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
}
