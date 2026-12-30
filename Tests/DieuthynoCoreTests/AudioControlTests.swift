import XCTest
@testable import DieuthynoCore

final class AudioControlTests: XCTestCase {
    private let builtInMic = AudioDeviceInfo(
        id: 10,
        uid: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone",
        transportType: .builtIn,
        hasInput: true,
        hasOutput: false,
        isBuiltInMic: true
    )

    private let usbMic = AudioDeviceInfo(
        id: 11,
        uid: "USB-Shure-MV7",
        name: "Shure MV7",
        transportType: .usb,
        hasInput: true,
        hasOutput: false
    )

    private let airPodsMic = AudioDeviceInfo(
        id: 12,
        uid: "AA-BB-CC:input",
        name: "AirPods Pro",
        transportType: .bluetooth,
        hasInput: true,
        hasOutput: false
    )

    private let virtualMic = AudioDeviceInfo(
        id: 13,
        uid: "BlackHole2ch_UID",
        name: "BlackHole 2ch",
        transportType: .virtual,
        hasInput: true,
        hasOutput: true
    )

    private let builtInSpeakers = AudioDeviceInfo(
        id: 20,
        uid: "BuiltInSpeakerDevice",
        name: "MacBook Pro Speakers",
        transportType: .builtIn,
        hasInput: false,
        hasOutput: true,
        isBuiltInSpeaker: true
    )

    private let wiredHeadphones = AudioDeviceInfo(
        id: 21,
        uid: "BuiltInHeadphoneDevice",
        name: "External Headphones",
        transportType: .builtIn,
        hasInput: false,
        hasOutput: true,
        isBuiltInSpeaker: false,
        isHeadphoneOutput: true
    )

    private let airPodsOutput = AudioDeviceInfo(
        id: 22,
        uid: "AA-BB-CC:output",
        name: "AirPods Pro",
        transportType: .bluetooth,
        hasInput: false,
        hasOutput: true,
        isHeadphoneOutput: true
    )

    // MARK: - Transport FourCC Mapping

    func testTransportTypeFourCCMapping() {
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x626C746E), .builtIn)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x626C7565), .bluetooth)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x626C6561), .bluetoothLE)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x75736220), .usb)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x68646D69), .hdmi)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x64707274), .displayPort)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x61697270), .airPlay)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x63637764), .continuityCamera)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x6363776C), .continuityCamera)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x63636170), .continuityCamera)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x66677270), .aggregate)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x67727570), .aggregate)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0x76697274), .virtual)
        XCTAssertEqual(AudioTransportType(coreAudioFourCC: 0xDEADBEEF), .unknown)

        XCTAssertTrue(AudioTransportType.bluetooth.isBluetooth)
        XCTAssertTrue(AudioTransportType.bluetoothLE.isBluetooth)
        XCTAssertFalse(AudioTransportType.usb.isBluetooth)
        XCTAssertFalse(AudioTransportType.continuityCamera.isBluetooth)
        XCTAssertEqual(AudioTransportType.continuityCamera.inputSymbolName, "iphone")
    }

    // MARK: - Bluetooth Mic Hijack Prevention

    func testPreventsBluetoothHijackUsingPreferredMic() {
        let config = AudioControlConfiguration(
            isEnabled: true,
            preventBluetoothMicHijack: true,
            preferredInputDeviceUID: usbMic.uid
        )
        let decision = AudioControlPolicy.evaluateInputOverride(
            currentInput: airPodsMic,
            availableInputs: [builtInMic, usbMic, airPodsMic, virtualMic],
            config: config
        )

        guard case .switchTo(let target, _) = decision else {
            return XCTFail("Expected switch to preferred USB mic")
        }
        XCTAssertEqual(target, usbMic)
    }

    func testFallsBackToBuiltInThenUSBMicWhenPreferredDisconnected() {
        let config = AudioControlConfiguration(
            isEnabled: true,
            preventBluetoothMicHijack: true,
            preferredInputDeviceUID: "Missing-Mic-UID"
        )

        let toBuiltIn = AudioControlPolicy.evaluateInputOverride(
            currentInput: airPodsMic,
            availableInputs: [virtualMic, usbMic, builtInMic, airPodsMic],
            config: config
        )
        if case .switchTo(let target, _) = toBuiltIn {
            XCTAssertEqual(target, builtInMic)
        } else {
            XCTFail("Expected fallback to built-in mic")
        }

        // Desktop Mac without built-in mic falls back to USB mic before virtual devices.
        let toUSB = AudioControlPolicy.evaluateInputOverride(
            currentInput: airPodsMic,
            availableInputs: [virtualMic, usbMic, airPodsMic],
            config: config
        )
        if case .switchTo(let target, _) = toUSB {
            XCTAssertEqual(target, usbMic)
        } else {
            XCTFail("Expected fallback to USB mic")
        }
    }

    func testNoOverrideWhenOnlyBluetoothMicAvailableOrDisabled() {
        let enabledConfig = AudioControlConfiguration(isEnabled: true, preventBluetoothMicHijack: true)
        XCTAssertEqual(
            AudioControlPolicy.evaluateInputOverride(currentInput: airPodsMic, availableInputs: [airPodsMic], config: enabledConfig),
            .noChange
        )

        let disabledConfig = AudioControlConfiguration(isEnabled: false, preventBluetoothMicHijack: true)
        XCTAssertEqual(
            AudioControlPolicy.evaluateInputOverride(currentInput: airPodsMic, availableInputs: [builtInMic, airPodsMic], config: disabledConfig),
            .noChange
        )
    }

    func testStrictPreferredInputEnforcementWhenEnabled() {
        let config = AudioControlConfiguration(
            isEnabled: true,
            preventBluetoothMicHijack: true,
            preferredInputDeviceUID: usbMic.uid,
            enforcePreferredInputWhenAvailable: true
        )
        let decision = AudioControlPolicy.evaluateInputOverride(
            currentInput: builtInMic,
            availableInputs: [builtInMic, usbMic],
            config: config
        )
        if case .switchTo(let target, _) = decision {
            XCTAssertEqual(target, usbMic)
        } else {
            XCTFail("Expected strict enforcement to switch to USB mic")
        }
    }

    // MARK: - Auto-Mute on Headphone Unplug

    func testAutoMuteOnHeadphoneOrBluetoothDisconnectToBuiltInSpeakers() {
        let config = AudioControlConfiguration(isEnabled: true, muteOutputOnHeadphonesUnplug: true)

        XCTAssertTrue(AudioControlPolicy.shouldAutoMuteOutputOnChange(previousOutput: wiredHeadphones, newOutput: builtInSpeakers, config: config))
        XCTAssertTrue(AudioControlPolicy.shouldAutoMuteOutputOnChange(previousOutput: airPodsOutput, newOutput: builtInSpeakers, config: config))

        // Plugging IN headphones should never mute.
        XCTAssertFalse(AudioControlPolicy.shouldAutoMuteOutputOnChange(previousOutput: builtInSpeakers, newOutput: wiredHeadphones, config: config))
        // Switching headphones to AirPods should not mute.
        XCTAssertFalse(AudioControlPolicy.shouldAutoMuteOutputOnChange(previousOutput: wiredHeadphones, newOutput: airPodsOutput, config: config))

        let guardOff = AudioControlConfiguration(isEnabled: true, muteOutputOnHeadphonesUnplug: false)
        XCTAssertFalse(AudioControlPolicy.shouldAutoMuteOutputOnChange(previousOutput: airPodsOutput, newOutput: builtInSpeakers, config: guardOff))
    }

    func testAutoMuteOnSharedUIDBuiltInHeadphoneDataSourceTransition() {
        let config = AudioControlConfiguration(isEnabled: true, muteOutputOnHeadphonesUnplug: true)

        let sharedBuiltInHeadphones = AudioDeviceInfo(
            id: 30,
            uid: "AppleHDAEngineOutput:1B,0,1,1:0",
            name: "MacBook Pro Output",
            transportType: .builtIn,
            hasInput: false,
            hasOutput: true,
            isBuiltInSpeaker: false,
            isHeadphoneOutput: true,
            outputDataSource: AudioDeviceInfo.headphoneDataSourceFourCC
        )
        let sharedBuiltInSpeakers = AudioDeviceInfo(
            id: 30,
            uid: "AppleHDAEngineOutput:1B,0,1,1:0",
            name: "MacBook Pro Output",
            transportType: .builtIn,
            hasInput: false,
            hasOutput: true,
            isBuiltInSpeaker: true,
            isHeadphoneOutput: false,
            outputDataSource: AudioDeviceInfo.internalSpeakerDataSourceFourCC
        )

        // Unplugging 3.5mm headphones switches data source 'hdpn' -> 'ispk' on the SAME built-in UID.
        XCTAssertTrue(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: sharedBuiltInHeadphones,
                newOutput: sharedBuiltInSpeakers,
                availableOutputs: [sharedBuiltInSpeakers],
                config: config
            )
        )

        // Plugging 3.5mm headphones IN ('ispk' -> 'hdpn') must NOT mute.
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: sharedBuiltInSpeakers,
                newOutput: sharedBuiltInHeadphones,
                availableOutputs: [sharedBuiltInHeadphones],
                config: config
            )
        )

        // Staying on internal speakers ('ispk' -> 'ispk') must NOT mute.
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: sharedBuiltInSpeakers,
                newOutput: sharedBuiltInSpeakers,
                availableOutputs: [sharedBuiltInSpeakers],
                config: config
            )
        )
    }

    func testManualAirPodsToSpeakersSwitchDoesNotFalseAutoMute() {
        let config = AudioControlConfiguration(isEnabled: true, muteOutputOnHeadphonesUnplug: true)

        // AirPods are STILL present in availableOutputs -> user manually switched in Control Center.
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers, airPodsOutput],
                config: config
            )
        )

        // AirPods disappeared from availableOutputs -> actual Bluetooth disconnect -> MUST auto-mute.
        XCTAssertTrue(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                config: config
            )
        )

        // Separate-UID wired headphones disappeared -> actual unplug -> MUST auto-mute.
        XCTAssertTrue(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: wiredHeadphones,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                config: config
            )
        )
    }

    func testBluetoothConnectBounceAndInputOverrideDoNotFalseAutoMute() {
        let config = AudioControlConfiguration(isEnabled: true, muteOutputOnHeadphonesUnplug: true)

        // Newly connecting Bluetooth output bouncing back to built-in speakers during handshake
        // (dwell < minimumBluetoothDwellInterval) must NOT auto-mute.
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                previousOutputDuration: 0.4,
                config: config
            )
        )

        // Settled Bluetooth output bouncing briefly right after blocking Bluetooth mic hijack
        // (HFP/SCO -> A2DP endpoint reset) must NOT auto-mute.
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                previousOutputDuration: 120.0,
                timeSinceBluetoothInputOverride: 0.3,
                config: config
            )
        )

        // Same Bluetooth headset changing UID suffix (e.g. ":output" -> base address) while still
        // present in availableOutputs must NOT auto-mute.
        let airPodsBaseUIDOutput = AudioDeviceInfo(
            id: 23,
            uid: "AA-BB-CC",
            name: "AirPods Pro",
            transportType: .bluetooth,
            hasInput: false,
            hasOutput: true,
            isHeadphoneOutput: true
        )
        XCTAssertFalse(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers, airPodsBaseUIDOutput],
                previousOutputDuration: 60.0,
                timeSinceBluetoothInputOverride: 30.0,
                config: config
            )
        )

        // Settled Bluetooth output actually disappearing outside the override grace period MUST auto-mute.
        XCTAssertTrue(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: airPodsOutput,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                previousOutputDuration: 10.0,
                timeSinceBluetoothInputOverride: 10.0,
                config: config
            )
        )

        // Wired headphones still auto-mute immediately even after short dwell.
        XCTAssertTrue(
            AudioControlPolicy.shouldAutoMuteOutputOnChange(
                previousOutput: wiredHeadphones,
                newOutput: builtInSpeakers,
                availableOutputs: [builtInSpeakers],
                previousOutputDuration: 0.2,
                timeSinceBluetoothInputOverride: 0.2,
                config: config
            )
        )
    }

    func testUnplugMuteIsReleasedOnlyWhenHeadphonesAreActiveAgain() {
        let muted = builtInSpeakers.uid
        XCTAssertTrue(AudioControlPolicy.shouldReleaseUnplugMute(mutedOutputUID: muted, activeOutput: airPodsOutput))
        XCTAssertTrue(AudioControlPolicy.shouldReleaseUnplugMute(mutedOutputUID: muted, activeOutput: wiredHeadphones))
        XCTAssertFalse(AudioControlPolicy.shouldReleaseUnplugMute(mutedOutputUID: muted, activeOutput: builtInSpeakers))
        XCTAssertFalse(AudioControlPolicy.shouldReleaseUnplugMute(mutedOutputUID: muted, activeOutput: nil))
        // Speakers the guard did not mute are never unmuted.
        XCTAssertFalse(AudioControlPolicy.shouldReleaseUnplugMute(mutedOutputUID: nil, activeOutput: airPodsOutput))
    }

    func testSleepMuteOnlyTargetsBuiltInSpeakers() {
        XCTAssertEqual(
            AudioControlPolicy.sleepMuteTarget(availableOutputs: [airPodsOutput, wiredHeadphones, builtInSpeakers]),
            builtInSpeakers
        )
        XCTAssertNil(AudioControlPolicy.sleepMuteTarget(availableOutputs: [airPodsOutput, wiredHeadphones]))
        XCTAssertNil(AudioControlPolicy.sleepMuteTarget(availableOutputs: []))
    }

    func testManuallyAllowedInputPreventsBounceBackForWiredOrUSBMic() {
        let config = AudioControlConfiguration(
            isEnabled: true,
            preventBluetoothMicHijack: true,
            preferredInputDeviceUID: builtInMic.uid,
            enforcePreferredInputWhenAvailable: true
        )

        // User explicitly selected USB mic -> must NOT bounce back to preferred built-in mic.
        let keptManualUSB = AudioControlPolicy.evaluateInputOverride(
            currentInput: usbMic,
            availableInputs: [builtInMic, usbMic],
            config: config,
            manuallyAllowedInputUID: usbMic.uid
        )
        XCTAssertEqual(keptManualUSB, .noChange)

        // If AirPods later connect and hijack input while USB mic was manually allowed,
        // Bluetooth hijack prevention still kicks in because currentInput != manuallyAllowedInputUID.
        let blockedBluetooth = AudioControlPolicy.evaluateInputOverride(
            currentInput: airPodsMic,
            availableInputs: [builtInMic, usbMic, airPodsMic],
            config: config,
            manuallyAllowedInputUID: usbMic.uid
        )
        if case .switchTo(let target, _) = blockedBluetooth {
            XCTAssertEqual(target, builtInMic)
        } else {
            XCTFail("Expected Bluetooth hijack to be overridden even when another mic was previously manually allowed")
        }
    }

    func testBestNonBluetoothInputPrefersWiredUSBMicOverContinuityCamera() {
        let iphoneMic = AudioDeviceInfo(
            id: 14,
            uid: "iPhone-Continuity-Mic",
            name: "iPhone Microphone",
            transportType: .continuityCamera,
            hasInput: true,
            hasOutput: false
        )
        let chosen = AudioControlPolicy.bestNonBluetoothInput(
            in: [iphoneMic, virtualMic, usbMic, airPodsMic],
            preferredUID: nil
        )
        XCTAssertEqual(chosen, usbMic)
    }

    // MARK: - Sorting & Codable

    func testDeviceSortingAndConfigurationCodable() throws {
        let sorted = AudioControlPolicy.sortedDevices([virtualMic, airPodsMic, usbMic, builtInMic])
        XCTAssertEqual(sorted.map(\.uid), [builtInMic.uid, usbMic.uid, airPodsMic.uid, virtualMic.uid])

        let config = AudioControlConfiguration(
            isEnabled: true,
            preventBluetoothMicHijack: true,
            preferredInputDeviceUID: usbMic.uid,
            preferredInputDeviceName: usbMic.name,
            enforcePreferredInputWhenAvailable: true,
            muteOutputOnSleep: true,
            muteOutputOnHeadphonesUnplug: true,
            micMuteShortcut: GlobalHotkey(keyCode: 46, modifiers: [.control, .option]),
            showStatusInMenuBarWhenPinned: false
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AudioControlConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }
}
