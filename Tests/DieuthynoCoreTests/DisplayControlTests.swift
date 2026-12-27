import XCTest
@testable import DieuthynoCore

final class DisplayControlTests: XCTestCase {
    // MARK: - DDC/CI Protocol Packets & Checksums

    func testBuildWritePacketChecksum() {
        // Set Brightness (0x10) to 50 (0x0032):
        // Checksum = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32
        let packet = DDCProtocol.buildWritePacket(vcpCode: DDCVCPCode.brightness.rawValue, value: 50)
        XCTAssertEqual(packet.count, 6)
        XCTAssertEqual(Array(packet[0..<5]), [0x84, 0x03, 0x10, 0x00, 0x32])
        let expectedChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32
        XCTAssertEqual(packet[5], expectedChecksum)
    }

    func testBuildReadRequestPacketChecksum() {
        let packet = DDCProtocol.buildReadRequestPacket(vcpCode: DDCVCPCode.audioVolume.rawValue)
        XCTAssertEqual(packet.count, 4)
        XCTAssertEqual(Array(packet[0..<3]), [0x82, 0x01, 0x62])
        let expectedChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x62
        XCTAssertEqual(packet[3], expectedChecksum)
    }

    func testParseValid11ByteAnd10ByteReadReplies() {
        // Full 11-byte reply starting with 0x6E: max = 100 (0x0064), current = 75 (0x004B)
        var full: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x4B]
        let fullChecksum = DDCProtocol.computeChecksum(seed: DDCProtocol.replySourceAddress, bytes: full)
        full.append(fullChecksum)

        let parsedFull = DDCProtocol.parseReadReply(full, expectedVCPCode: 0x10)
        XCTAssertEqual(parsedFull, DDCReadReply(vcpCode: 0x10, currentValue: 75, maxValue: 100))
        XCTAssertEqual(parsedFull?.normalizedFraction ?? -1, 0.75, accuracy: 0.0001)

        // Stripped 10-byte reply starting with 0x88
        var stripped: [UInt8] = [0x88, 0x02, 0x00, 0x62, 0x00, 0x00, 0x64, 0x00, 0x28]
        let strippedChecksum = DDCProtocol.computeChecksum(
            seed: DDCProtocol.replySourceAddress ^ DDCProtocol.writeAddressByte,
            bytes: stripped
        )
        stripped.append(strippedChecksum)

        let parsedStripped = DDCProtocol.parseReadReply(stripped, expectedVCPCode: 0x62)
        XCTAssertEqual(parsedStripped, DDCReadReply(vcpCode: 0x62, currentValue: 40, maxValue: 100))
    }

    func testParseRejectsCorruptedChecksumOrErrorResultOrWrongVCP() {
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x50]
        let validChecksum = DDCProtocol.computeChecksum(seed: DDCProtocol.replySourceAddress, bytes: reply)
        reply.append(validChecksum ^ 0xFF) // corrupt checksum
        XCTAssertNil(DDCProtocol.parseReadReply(reply, expectedVCPCode: 0x10))

        // Unsupported VCP result code (0x01)
        var unsupported: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x10, 0x00, 0x00, 0x64, 0x00, 0x50]
        unsupported.append(DDCProtocol.computeChecksum(seed: DDCProtocol.replySourceAddress, bytes: unsupported))
        XCTAssertNil(DDCProtocol.parseReadReply(unsupported, expectedVCPCode: 0x10))

        // Mismatched VCP code
        var wrongVCP: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 0x64, 0x00, 0x50]
        wrongVCP.append(DDCProtocol.computeChecksum(seed: DDCProtocol.replySourceAddress, bytes: wrongVCP))
        XCTAssertNil(DDCProtocol.parseReadReply(wrongVCP, expectedVCPCode: 0x10))
    }

    // MARK: - Curves, Steps, Sync, and Debounce

    func testRawAndNormalizedConversionsAndSoftwareGammaFloor() {
        XCTAssertEqual(DisplayControlEngine.rawVCPValue(fromNormalized: 0.5, maxRaw: 100), 50)
        XCTAssertEqual(DisplayControlEngine.rawVCPValue(fromNormalized: 1.5, maxRaw: 255), 255)
        XCTAssertEqual(DisplayControlEngine.rawVCPValue(fromNormalized: -0.2, maxRaw: 100), 0)
        XCTAssertEqual(DisplayControlEngine.normalizedValue(fromRaw: 50, maxRaw: 200), 0.25, accuracy: 0.0001)

        // Software dimming enforces safe minimum floor (0.15) at 0% brightness.
        XCTAssertEqual(DisplayControlEngine.softwareGammaScale(forNormalizedBrightness: 0.0), 0.15, accuracy: 0.0001)
        XCTAssertEqual(DisplayControlEngine.softwareGammaScale(forNormalizedBrightness: 1.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(DisplayControlEngine.softwareGammaScale(forNormalizedBrightness: 0.5), 0.575, accuracy: 0.0001)
    }

    func testMediaKeyStepsNormalAndFine() {
        let up = DisplayControlEngine.adjustedLevel(current: 0.50, stepPercent: 6, increasing: true, fineStep: false)
        XCTAssertEqual(up, 0.56, accuracy: 0.0001)

        let fineDown = DisplayControlEngine.adjustedLevel(current: 0.50, stepPercent: 8, increasing: false, fineStep: true)
        XCTAssertEqual(fineDown, 0.48, accuracy: 0.0001)

        let clampedTop = DisplayControlEngine.adjustedLevel(current: 0.98, stepPercent: 10, increasing: true)
        XCTAssertEqual(clampedTop, 1.0, accuracy: 0.0001)
    }

    func testBuiltInBrightnessSyncDeltaAndClamping() {
        // Initial sync matches built-in directly.
        XCTAssertEqual(
            DisplayControlEngine.syncedExternalBrightness(builtInBrightness: 0.65, previousBuiltIn: nil, currentExternal: 0.9),
            0.65,
            accuracy: 0.0001
        )
        // Subsequent changes apply delta.
        XCTAssertEqual(
            DisplayControlEngine.syncedExternalBrightness(builtInBrightness: 0.75, previousBuiltIn: 0.65, currentExternal: 0.40),
            0.50,
            accuracy: 0.0001
        )
    }

    func testDDCDebounceSchedulerThrottlesAndCoalesces() {
        var scheduler = DDCDebounceScheduler(minimumIntervalSeconds: 0.05)

        // First write sends immediately.
        XCTAssertEqual(
            scheduler.enqueue(displayID: 2, vcpCode: .brightness, value: 40, now: 10.0),
            .sendNow(value: 40)
        )

        // Rapid follow-ups coalesce to latest value and defer until 10.05.
        XCTAssertEqual(
            scheduler.enqueue(displayID: 2, vcpCode: .brightness, value: 45, now: 10.01),
            .deferUntil(uptime: 10.05)
        )
        XCTAssertEqual(
            scheduler.enqueue(displayID: 2, vcpCode: .brightness, value: 52, now: 10.02),
            .deferUntil(uptime: 10.05)
        )

        // Flush returns only the latest coalesced value.
        XCTAssertEqual(scheduler.flush(displayID: 2, vcpCode: .brightness, now: 10.05), 52)
        XCTAssertNil(scheduler.flush(displayID: 2, vcpCode: .brightness, now: 10.06))

        // Different VCP code on same display is independent.
        XCTAssertEqual(
            scheduler.enqueue(displayID: 2, vcpCode: .audioVolume, value: 30, now: 10.06),
            .sendNow(value: 30)
        )
    }

    func testConfigurationClampingAndCodable() throws {
        let profile = SavedDisplayProfile(brightness: 0.8, contrast: 0.65, volume: 0.4, isMuted: true)
        let config = DisplayControlConfiguration(
            isEnabled: true,
            interceptBrightnessKeys: true,
            interceptVolumeKeys: true,
            mediaKeyTargetMode: .allExternalDisplays,
            brightnessStepPercent: 99,
            volumeStepPercent: 0,
            showContrastSlider: true,
            enableSoftwareDimmingFallback: true,
            syncWithBuiltInDisplay: true,
            showOSD: false,
            showBrightnessInMenuBarWhenPinned: true,
            savedProfiles: ["100-200-300": profile]
        )

        XCTAssertEqual(config.brightnessStepPercent, DisplayControlConfiguration.maxStepPercent)
        XCTAssertEqual(config.volumeStepPercent, DisplayControlConfiguration.minStepPercent)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(DisplayControlConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    // MARK: - Audio Volume Capability & Unmute Math

    func testSupportsAudioVolumeAndMuteDecoding() {
        let validVolume = DDCReadReply(vcpCode: DDCVCPCode.audioVolume.rawValue, currentValue: 40, maxValue: 100)
        let zeroMaxVolume = DDCReadReply(vcpCode: DDCVCPCode.audioVolume.rawValue, currentValue: 0, maxValue: 0)

        XCTAssertTrue(DisplayControlEngine.supportsAudioVolume(volumeReply: validVolume))
        XCTAssertFalse(DisplayControlEngine.supportsAudioVolume(volumeReply: zeroMaxVolume))
        XCTAssertFalse(DisplayControlEngine.supportsAudioVolume(volumeReply: nil))

        // MCCS 0x8D: 1 = muted, 2 = unmuted
        let mutedReply = DDCReadReply(vcpCode: DDCVCPCode.audioMute.rawValue, currentValue: 1, maxValue: 2)
        let unmutedReply = DDCReadReply(vcpCode: DDCVCPCode.audioMute.rawValue, currentValue: 2, maxValue: 2)
        let invalidReply = DDCReadReply(vcpCode: DDCVCPCode.audioMute.rawValue, currentValue: 0, maxValue: 2)

        XCTAssertEqual(DisplayControlEngine.isMuted(fromAudioMuteReply: mutedReply), true)
        XCTAssertEqual(DisplayControlEngine.isMuted(fromAudioMuteReply: unmutedReply), false)
        XCTAssertNil(DisplayControlEngine.isMuted(fromAudioMuteReply: invalidReply))
        XCTAssertNil(DisplayControlEngine.isMuted(fromAudioMuteReply: nil))

        XCTAssertTrue(DisplayControlEngine.shouldUnmuteOnVolumeChange(wasMuted: true, newVolume: 0.25))
        XCTAssertFalse(DisplayControlEngine.shouldUnmuteOnVolumeChange(wasMuted: true, newVolume: 0.0))
        XCTAssertFalse(DisplayControlEngine.shouldUnmuteOnVolumeChange(wasMuted: false, newVolume: 0.5))
    }

    func testExternalDisplayStateSupportsAudioVolumeBackwardsCompatibleCodable() throws {
        // Legacy JSON missing supportsAudioVolume decodes with supportsAudioVolume == false.
        let legacyJSON = Data("""
        {
          "id": 42,
          "profileKey": "100-200-300",
          "name": "Dell U2723QE",
          "vendorNumber": 100,
          "modelNumber": 200,
          "serialNumber": 300,
          "supportsDDC": true,
          "controlMode": "ddcHardware",
          "brightness": 0.7,
          "contrast": 0.75,
          "volume": 0.5,
          "isMuted": false,
          "maxBrightnessRaw": 100,
          "maxContrastRaw": 100,
          "maxVolumeRaw": 100
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(ExternalDisplayState.self, from: legacyJSON)
        XCTAssertTrue(decoded.supportsDDC)
        XCTAssertFalse(decoded.supportsAudioVolume)

        // Identical monitors without serial use location to differentiate profile keys.
        let keyA = ExternalDisplayState.makeProfileKey(vendor: 100, model: 200, serial: 0, name: "LG UltraFine", location: "IOService:/dispext0")
        let keyB = ExternalDisplayState.makeProfileKey(vendor: 100, model: 200, serial: 0, name: "LG UltraFine", location: "IOService:/dispext1")
        XCTAssertNotEqual(keyA, keyB)
    }

    // MARK: - Identical Monitor Hardware Endpoint Matching

    func testIdenticalMonitorMatchingByEDIDSerialAndLocation() {
        var edidA = Data(repeating: 0, count: 128)
        edidA[12] = 0x78; edidA[13] = 0x56; edidA[14] = 0x34; edidA[15] = 0x12 // 0x12345678
        var edidB = Data(repeating: 0, count: 128)
        edidB[12] = 0xEF; edidB[13] = 0xCD; edidB[14] = 0xAB; edidB[15] = 0x90 // 0x90ABCDEF

        XCTAssertEqual(DisplayControlEngine.extractSerialNumber(fromEDID: edidA), 0x12345678)
        XCTAssertEqual(DisplayControlEngine.extractSerialNumber(fromEDID: edidB), 0x90ABCDEF)
        XCTAssertNil(DisplayControlEngine.extractSerialNumber(fromEDID: Data(repeating: 0, count: 128)))

        // Two identical monitors (same vendor/model/name) enumerated in reversed order relative to IORegistry services.
        let display1 = DDCDisplayIdentity(
            displayID: 101,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0x12345678,
            unitNumber: 1,
            name: "LG UltraFine",
            location: "IOService:/AppleARMPE/arm-io/dispext1/AppleCLCD2",
            edid: edidA
        )
        let display2 = DDCDisplayIdentity(
            displayID: 102,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0x90ABCDEF,
            unitNumber: 2,
            name: "LG UltraFine",
            location: "IOService:/AppleARMPE/arm-io/dispext0/AppleCLCD2",
            edid: edidB
        )

        let service0 = DDCHardwareServiceDescriptor(
            index: 0,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0x90ABCDEF,
            productName: "LG UltraFine",
            registryPath: "IOService:/AppleARMPE/arm-io/dispext0/DCPAVServiceProxy",
            edid: edidB
        )
        let service1 = DDCHardwareServiceDescriptor(
            index: 1,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0x12345678,
            productName: "LG UltraFine",
            registryPath: "IOService:/AppleARMPE/arm-io/dispext1/DCPAVServiceProxy",
            edid: edidA
        )

        let byEDID = DisplayControlEngine.matchHardwareServices(
            displays: [display1, display2],
            services: [service0, service1]
        )
        XCTAssertEqual(byEDID[101], 1)
        XCTAssertEqual(byEDID[102], 0)

        // Without EDID, matches by dispext port location even if serials are zero.
        let locDisplay1 = DDCDisplayIdentity(
            displayID: 201,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0,
            unitNumber: 1,
            name: "LG UltraFine",
            location: "IOService:/AppleARMPE/arm-io/dispext1/AppleCLCD2"
        )
        let locDisplay2 = DDCDisplayIdentity(
            displayID: 202,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            serialNumber: 0,
            unitNumber: 2,
            name: "LG UltraFine",
            location: "IOService:/AppleARMPE/arm-io/dispext0/AppleCLCD2"
        )
        let locService0 = DDCHardwareServiceDescriptor(
            index: 0,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            registryPath: "IOService:/AppleARMPE/arm-io/dispext0/DCPAVServiceProxy"
        )
        let locService1 = DDCHardwareServiceDescriptor(
            index: 1,
            vendorNumber: 0x1E6D,
            modelNumber: 0x5B7F,
            registryPath: "IOService:/AppleARMPE/arm-io/dispext1/DCPAVServiceProxy"
        )

        let byLocation = DisplayControlEngine.matchHardwareServices(
            displays: [locDisplay1, locDisplay2],
            services: [locService0, locService1]
        )
        XCTAssertEqual(byLocation[201], 1)
        XCTAssertEqual(byLocation[202], 0)

        // Without EDID or location, matches by non-zero serial number.
        let serDisplay1 = DDCDisplayIdentity(displayID: 301, vendorNumber: 10, modelNumber: 20, serialNumber: 111)
        let serDisplay2 = DDCDisplayIdentity(displayID: 302, vendorNumber: 10, modelNumber: 20, serialNumber: 222)
        let serService0 = DDCHardwareServiceDescriptor(index: 0, vendorNumber: 10, modelNumber: 20, serialNumber: 222)
        let serService1 = DDCHardwareServiceDescriptor(index: 1, vendorNumber: 10, modelNumber: 20, serialNumber: 111)

        let bySerial = DisplayControlEngine.matchHardwareServices(
            displays: [serDisplay1, serDisplay2],
            services: [serService0, serService1]
        )
        XCTAssertEqual(bySerial[301], 1)
        XCTAssertEqual(bySerial[302], 0)
    }

    func testProbeKeepsSavedVolumeOfMutedDisplay() {
        XCTAssertEqual(DisplayControlEngine.probedVolume(reading: 0, saved: 0.6, isMuted: true), 0.6)
        XCTAssertEqual(DisplayControlEngine.probedVolume(reading: 0.3, saved: 0.6, isMuted: true), 0.3)
        XCTAssertEqual(DisplayControlEngine.probedVolume(reading: 0, saved: 0.6, isMuted: false), 0)
    }
}
