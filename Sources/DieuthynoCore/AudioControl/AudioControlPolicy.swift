import Foundation

/// Outcome of evaluating whether default audio input should be overridden.
public enum AudioInputOverrideDecision: Equatable, Sendable {
    case noChange
    case switchTo(device: AudioDeviceInfo, reason: String)
}

/// Pure, deterministic audio routing and safety guard policy engine.
public enum AudioControlPolicy {
    /// Decides whether the current default input device should be switched back to a preferred
    /// or non-Bluetooth microphone to avoid Bluetooth SCO mono output degradation.
    public static func evaluateInputOverride(
        currentInput: AudioDeviceInfo?,
        availableInputs: [AudioDeviceInfo],
        config: AudioControlConfiguration,
        manuallyAllowedInputUID: String? = nil
    ) -> AudioInputOverrideDecision {
        guard config.isEnabled else {
            return .noChange
        }

        if let manuallyAllowedInputUID,
           currentInput?.uid == manuallyAllowedInputUID {
            return .noChange
        }

        let validInputs = availableInputs.filter(\.hasInput)
        guard !validInputs.isEmpty else {
            return .noChange
        }

        // Case 1: Bluetooth mic hijack prevention.
        if config.preventBluetoothMicHijack,
           let current = currentInput,
           current.transportType.isBluetooth {
            guard let replacement = bestNonBluetoothInput(in: validInputs, preferredUID: config.preferredInputDeviceUID),
                  replacement.uid != current.uid
            else {
                return .noChange
            }
            return .switchTo(
                device: replacement,
                reason: "Kept \(replacement.name) when \(current.name) connected"
            )
        }

        // Case 2: Optional strict preferred input enforcement.
        if config.enforcePreferredInputWhenAvailable,
           let preferredUID = config.preferredInputDeviceUID,
           let preferred = validInputs.first(where: { $0.uid == preferredUID }),
           currentInput?.uid != preferred.uid {
            return .switchTo(
                device: preferred,
                reason: "Locked input to \(preferred.name)"
            )
        }

        return .noChange
    }

    /// Picks the highest-priority non-Bluetooth input device:
    /// 1. User-selected preferred input UID (if present and non-Bluetooth)
    /// 2. Built-in microphone
    /// 3. External wired hardware mic (USB / Thunderbolt / PCI)
    /// 4. Any other non-Bluetooth input (Continuity Camera / virtual / aggregate as last resort)
    public static func bestNonBluetoothInput(
        in availableInputs: [AudioDeviceInfo],
        preferredUID: String?
    ) -> AudioDeviceInfo? {
        let nonBluetooth = availableInputs.filter { $0.hasInput && !$0.transportType.isBluetooth }
        guard !nonBluetooth.isEmpty else { return nil }

        if let preferredUID,
           let exact = nonBluetooth.first(where: { $0.uid == preferredUID }) {
            return exact
        }

        if let builtIn = nonBluetooth.first(where: { $0.isBuiltInMic || $0.transportType == .builtIn }) {
            return builtIn
        }

        if let hardware = nonBluetooth.first(where: {
            !$0.transportType.isVirtualOrAggregate && $0.transportType != .continuityCamera
        }) {
            return hardware
        }

        return nonBluetooth.first
    }

    /// Minimum time a Bluetooth output must remain active before a fallback to built-in speakers
    /// is treated as a real disconnect rather than a connect-time handshake/profile bounce.
    public static let minimumBluetoothDwellInterval: TimeInterval = 3.0

    /// Grace period after switching default input away from a Bluetooth headset during which a
    /// transient output fallback (caused by HFP/SCO -> A2DP endpoint teardown) must not auto-mute.
    public static let bluetoothInputOverrideGraceInterval: TimeInterval = 2.5

    /// Returns `true` when audio output transitioned from headphones or a Bluetooth headset
    /// back to built-in Mac speakers due to an actual unplug/disconnect (not a manual output switch
    /// or a Bluetooth connect-time/profile-reconfiguration bounce) and the user enabled the
    /// headphone-unplug mute guard.
    public static func shouldAutoMuteOutputOnChange(
        previousOutput: AudioDeviceInfo?,
        newOutput: AudioDeviceInfo?,
        availableOutputs: [AudioDeviceInfo]? = nil,
        previousOutputDuration: TimeInterval? = nil,
        timeSinceBluetoothInputOverride: TimeInterval? = nil,
        config: AudioControlConfiguration
    ) -> Bool {
        guard config.isEnabled, config.muteOutputOnHeadphonesUnplug else {
            return false
        }
        guard let previousOutput, let newOutput, newOutput.isBuiltInSpeaker else {
            return false
        }

        // Case 1: Shared-UID built-in output switched its data source from wired 3.5mm headphones
        // ('hdpn') to internal speakers ('ispk') when headphones were physically unplugged.
        if previousOutput.uid == newOutput.uid {
            let wasHeadphoneSource = previousOutput.outputDataSource == AudioDeviceInfo.headphoneDataSourceFourCC
                || previousOutput.isHeadphoneOutput
            let isInternalSpeakerSource = newOutput.outputDataSource == AudioDeviceInfo.internalSpeakerDataSourceFourCC
                || (!newOutput.isHeadphoneOutput && newOutput.isBuiltInSpeaker)
            return wasHeadphoneSource && isInternalSpeakerSource
        }

        // Case 2: Separate-UID headphones or Bluetooth headset switched to built-in speakers.
        let wasPersonalHeadphones = previousOutput.isHeadphoneOutput || previousOutput.transportType.isBluetooth
        guard wasPersonalHeadphones else {
            return false
        }

        if previousOutput.transportType.isBluetooth {
            // Ignore transient fallbacks while a Bluetooth headset is still completing its initial
            // connection handshake (e.g. AirPods handoff or A2DP/HFP profile negotiation).
            if let previousOutputDuration, previousOutputDuration < minimumBluetoothDwellInterval {
                return false
            }
            // Ignore transient fallbacks immediately after kicking a Bluetooth headset off the
            // default input, which can trigger an HFP/SCO -> A2DP CoreAudio endpoint reset.
            if let timeSinceBluetoothInputOverride,
               timeSinceBluetoothInputOverride >= 0,
               timeSinceBluetoothInputOverride < bluetoothInputOverrideGraceInterval {
                return false
            }
        }

        // Only mute if the previous headphone/Bluetooth device actually disconnected.
        // If it is still available, the user manually switched outputs (e.g. in Control Center)
        // or the Bluetooth device swapped CoreAudio endpoints while staying connected.
        if let availableOutputs {
            let previousStillConnected: Bool
            if previousOutput.transportType.isBluetooth {
                let previousIdentity = normalizedBluetoothIdentity(for: previousOutput.uid)
                previousStillConnected = availableOutputs.contains { candidate in
                    candidate.uid == previousOutput.uid ||
                        (candidate.transportType.isBluetooth &&
                         normalizedBluetoothIdentity(for: candidate.uid) == previousIdentity)
                }
            } else {
                previousStillConnected = availableOutputs.contains { $0.uid == previousOutput.uid }
            }
            if previousStillConnected {
                return false
            }
        }

        return true
    }

    /// Returns `true` when a mute applied by the headphone-unplug guard should be lifted because
    /// headphones are the active output again (a reconnect, or a connect-time bounce that settled).
    public static func shouldReleaseUnplugMute(mutedOutputUID: String?, activeOutput: AudioDeviceInfo?) -> Bool {
        guard mutedOutputUID != nil, let activeOutput else { return false }
        return activeOutput.isHeadphoneOutput || activeOutput.transportType.isBluetooth
    }

    /// Picks the output to mute before system sleep: only ever the built-in speakers, even when
    /// another output is active, since macOS falls back to them if that output is gone on wake.
    /// Muting a headset instead would leave it muted the next time it connects.
    public static func sleepMuteTarget(availableOutputs: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        availableOutputs.first(where: \.isBuiltInSpeaker)
    }

    /// Normalizes a Bluetooth CoreAudio UID by stripping trailing `:output` / `:input` stream
    /// suffixes so profile/endpoint swaps on the same headset match as the same physical device.
    static func normalizedBluetoothIdentity(for uid: String) -> String {
        let lowered = uid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in [":output", ":input"] {
            if lowered.hasSuffix(suffix) {
                return String(lowered.dropLast(suffix.count))
            }
        }
        return lowered
    }

    /// Sorts audio devices consistently: built-in first, then USB/hardware, Bluetooth, HDMI, virtual,
    /// ordered alphabetically within each transport tier.
    public static func sortedDevices(_ devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.sorted { lhs, rhs in
            if lhs.transportType.sortRank != rhs.transportType.sortRank {
                return lhs.transportType.sortRank < rhs.transportType.sortRank
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.uid < rhs.uid
        }
    }
}
