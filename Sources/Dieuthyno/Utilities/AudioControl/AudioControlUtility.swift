import AppKit
import CoreAudio
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class AudioControlUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.audioControl.configuration"

    public let descriptor = UtilityDescriptor(
        id: "audio-control",
        name: "Audio & Mic Lock",
        shortName: "Audio",
        subtitle: "Audio quick-switch & Bluetooth mic lock",
        symbolName: "headphones"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: AudioControlConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            let enabledChanged = configuration.isEnabled != oldValue.isEnabled
            if enabledChanged || configuration.micMuteShortcut != oldValue.micMuteShortcut {
                reconcileHotkey()
            }
            if enabledChanged {
                reconcileRuntimeServices()
                if configuration.isEnabled && isStarted {
                    manuallyAllowedInputUID = nil
                    refreshDevices(checkOutputUnplug: false)
                    applyInputPolicyIfNeeded()
                }
            } else if configuration.isEnabled && (
                configuration.preventBluetoothMicHijack != oldValue.preventBluetoothMicHijack ||
                configuration.preferredInputDeviceUID != oldValue.preferredInputDeviceUID ||
                configuration.enforcePreferredInputWhenAvailable != oldValue.enforcePreferredInputWhenAvailable
            ) {
                manuallyAllowedInputUID = nil
                applyInputPolicyIfNeeded()
            }
            onStateChange?()
        }
    }

    public private(set) var outputDevices: [AudioDeviceInfo] = []
    public private(set) var inputDevices: [AudioDeviceInfo] = []
    public private(set) var defaultOutputID: UInt32?
    public private(set) var defaultInputID: UInt32?
    public private(set) var isMicMuted: Bool = false
    public private(set) var lastGuardNotice: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<AudioControlConfiguration>
    @ObservationIgnored
    private let audioController = CoreAudioController()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var lastObservedOutput: AudioDeviceInfo?
    @ObservationIgnored
    private var lastObservedOutputSince: TimeInterval?
    @ObservationIgnored
    private var lastBluetoothInputOverrideAt: TimeInterval?
    /// Output muted by the headphone-unplug guard, so the mute can be lifted when headphones return.
    @ObservationIgnored
    private var unplugMutedOutputUID: String?
    @ObservationIgnored
    private var manuallyAllowedInputUID: String?
    @ObservationIgnored
    private var isApplyingInputOverride: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var environmentChangeTask: Task<Void, Never>?
    @ObservationIgnored
    private var pendingCheckOutputUnplug: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var sleepObserver: NSObjectProtocol?
    @ObservationIgnored
    private var isStarted: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        configuration.isEnabled ? .active : .disabled
    }

    public var menuBarSymbolName: String {
        if configuration.isEnabled && isMicMuted {
            return "mic.slash.fill"
        }
        return descriptor.symbolName
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled, configuration.showStatusInMenuBarWhenPinned else {
            return nil
        }
        return isMicMuted ? "Muted" : nil
    }

    public var activeOutputDevice: AudioDeviceInfo? {
        outputDevices.first { $0.id == defaultOutputID }
    }

    public var activeInputDevice: AudioDeviceInfo? {
        inputDevices.first { $0.id == defaultInputID }
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Audio control off"
        }
        if isMicMuted {
            if let outName = activeOutputDevice?.name {
                return "Mic muted · \(outName)"
            }
            return "Microphone muted"
        }
        if let outName = activeOutputDevice?.name {
            return configuration.preventBluetoothMicHijack ? "\(outName) · Mic lock on" : outName
        }
        return configuration.preventBluetoothMicHijack ? "Bluetooth mic lock on" : "Ready"
    }

    public init(defaults: UserDefaults = .standard) {
        let configStore = CodableDefaultsStore<AudioControlConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "AudioControl"
        )
        self.configStore = configStore
        self.configuration = configStore.load(default: AudioControlConfiguration())

        self.audioController.onDevicesChanged = { [weak self] in
            self?.handleAudioEnvironmentChange(checkOutputUnplug: true)
        }
        self.audioController.onDefaultOutputChanged = { [weak self] in
            self?.handleAudioEnvironmentChange(checkOutputUnplug: true)
        }
        self.audioController.onOutputDataSourceChanged = { [weak self] in
            self?.handleAudioEnvironmentChange(checkOutputUnplug: true)
        }
        self.audioController.onDefaultInputChanged = { [weak self] in
            self?.handleAudioEnvironmentChange(checkOutputUnplug: false)
        }
        self.audioController.onInputMuteStateChanged = { [weak self] in
            self?.refreshMicMuteState(notify: true)
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self, self.configuration.isEnabled else { return }
            self.toggleMicMute(notifyHUD: true)
        }
    }

    deinit {
        environmentChangeTask?.cancel()
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        reconcileRuntimeServices()
        reconcileHotkey()
        if configuration.isEnabled {
            refreshDevices(checkOutputUnplug: false)
            applyInputPolicyIfNeeded()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        cancelPendingEnvironmentChange()
        removeSleepObserver()
        hotkeyManager.unregister()
        audioController.stop()
        lastObservedOutput = nil
        lastObservedOutputSince = nil
        lastBluetoothInputOverrideAt = nil
    }

    public func refreshPermissions() {}

    public func selectOutput(_ device: AudioDeviceInfo) {
        guard audioController.setDefaultOutput(deviceID: device.id) else { return }
        defaultOutputID = device.id
        if lastObservedOutput?.uid != device.uid {
            // Start the dwell clock so a connect-time bounce right after this pick is not
            // mistaken for a disconnect.
            lastObservedOutputSince = ProcessInfo.processInfo.systemUptime
        }
        lastObservedOutput = device
        onStateChange?()
    }

    public func selectInput(_ device: AudioDeviceInfo) {
        // Respect any explicit manual input selection (Bluetooth, USB, wired, etc.)
        // until it disconnects or policy settings are changed.
        let wasBluetoothInput = activeInputDevice?.transportType.isBluetooth == true
        manuallyAllowedInputUID = device.uid
        guard audioController.setDefaultInput(deviceID: device.id) else { return }
        defaultInputID = device.id
        if wasBluetoothInput && !device.transportType.isBluetooth {
            lastBluetoothInputOverrideAt = ProcessInfo.processInfo.systemUptime
        }
        refreshMicMuteState(notify: false)
        onStateChange?()
    }

    public func setPreferredInput(_ device: AudioDeviceInfo?) {
        var updated = configuration
        updated.preferredInputDeviceUID = device?.uid
        updated.preferredInputDeviceName = device?.name
        configuration = updated
    }

    public func toggleMicMute(notifyHUD: Bool = false) {
        guard let inputID = defaultInputID ?? audioController.defaultInputDeviceID() else { return }
        let targetMute = !isMicMuted
        let uid = inputDevices.first(where: { $0.id == inputID })?.uid
        if audioController.setInputMuted(targetMute, deviceID: inputID, uid: uid) {
            isMicMuted = targetMute
            if notifyHUD {
                emitMicMuteHUD(isMuted: targetMute)
            }
            onStateChange?()
        }
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            AudioControlPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            AudioControlSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func reconcileRuntimeServices() {
        if isStarted && configuration.isEnabled {
            installSleepObserver()
            audioController.start()
        } else {
            cancelPendingEnvironmentChange()
            audioController.stop()
            removeSleepObserver()
        }
    }

    private func cancelPendingEnvironmentChange() {
        environmentChangeTask?.cancel()
        environmentChangeTask = nil
        pendingCheckOutputUnplug = false
    }

    private func handleAudioEnvironmentChange(checkOutputUnplug: Bool) {
        guard isStarted, configuration.isEnabled else { return }
        if checkOutputUnplug {
            pendingCheckOutputUnplug = true
        }
        environmentChangeTask?.cancel()
        environmentChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self, self.isStarted, self.configuration.isEnabled else { return }
            let shouldCheckUnplug = self.pendingCheckOutputUnplug
            self.pendingCheckOutputUnplug = false
            self.environmentChangeTask = nil
            self.refreshDevices(checkOutputUnplug: shouldCheckUnplug)
            self.applyInputPolicyIfNeeded()
            self.onStateChange?()
        }
    }

    private func refreshDevices(checkOutputUnplug: Bool) {
        let all = audioController.allDevices()
        outputDevices = AudioControlPolicy.sortedDevices(all.filter(\.hasOutput))
        inputDevices = AudioControlPolicy.sortedDevices(all.filter(\.hasInput))
        defaultOutputID = audioController.defaultOutputDeviceID()
        defaultInputID = audioController.defaultInputDeviceID()

        if let allowedUID = manuallyAllowedInputUID,
           !inputDevices.contains(where: { $0.uid == allowedUID }) {
            manuallyAllowedInputUID = nil
        }

        let now = ProcessInfo.processInfo.systemUptime
        let currentOutput = activeOutputDevice
        let previousOutputDuration = lastObservedOutputSince.map { max(0, now - $0) }
        let timeSinceBluetoothInputOverride = lastBluetoothInputOverrideAt.map { max(0, now - $0) }
        if checkOutputUnplug,
           AudioControlPolicy.shouldAutoMuteOutputOnChange(
               previousOutput: lastObservedOutput,
               newOutput: currentOutput,
               availableOutputs: outputDevices,
               previousOutputDuration: previousOutputDuration,
               timeSinceBluetoothInputOverride: timeSinceBluetoothInputOverride,
               config: configuration
           ),
           let currentOutput,
           !audioController.isOutputMuted(deviceID: currentOutput.id) {
            // Speakers the user had already muted are left alone, so they are not unmuted later.
            if audioController.setOutputMuted(true, deviceID: currentOutput.id) {
                unplugMutedOutputUID = currentOutput.uid
                lastGuardNotice = "Muted speakers after headphones unplugged"
            }
        } else if AudioControlPolicy.shouldReleaseUnplugMute(
            mutedOutputUID: unplugMutedOutputUID,
            activeOutput: currentOutput
        ), let mutedOutput = outputDevices.first(where: { $0.uid == unplugMutedOutputUID }) {
            _ = audioController.setOutputMuted(false, deviceID: mutedOutput.id)
            unplugMutedOutputUID = nil
        }
        if currentOutput?.uid != lastObservedOutput?.uid {
            lastObservedOutputSince = (currentOutput != nil && checkOutputUnplug) ? now : nil
        }
        lastObservedOutput = currentOutput

        refreshMicMuteState(notify: false)
    }

    private func applyInputPolicyIfNeeded() {
        guard !isApplyingInputOverride else { return }
        guard configuration.isEnabled else { return }

        let currentInput = activeInputDevice
        let decision = AudioControlPolicy.evaluateInputOverride(
            currentInput: currentInput,
            availableInputs: inputDevices,
            config: configuration,
            manuallyAllowedInputUID: manuallyAllowedInputUID
        )

        guard case .switchTo(let target, let reason) = decision else {
            return
        }
        let blocksBluetoothMic = configuration.preventBluetoothMicHijack
            && currentInput?.transportType.isBluetooth == true

        isApplyingInputOverride = true
        defer { isApplyingInputOverride = false }

        if audioController.setDefaultInput(deviceID: target.id) {
            defaultInputID = target.id
            if currentInput?.transportType.isBluetooth == true {
                lastBluetoothInputOverrideAt = ProcessInfo.processInfo.systemUptime
            }
            lastGuardNotice = reason
            refreshMicMuteState(notify: false)
            emitInputOverrideHUD(reason: reason, blocksBluetoothMic: blocksBluetoothMic)
        }
    }

    private func emitMicMuteHUD(isMuted: Bool) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isMuted ? "Microphone Muted" : "Microphone Live",
                subtitle: activeInputDevice?.name ?? "Default Input",
                symbolName: isMuted ? "mic.slash.fill" : "mic.fill",
                accent: isMuted ? .orange : .green,
                duration: 2.0
            )
        )
    }

    private func emitInputOverrideHUD(reason: String, blocksBluetoothMic: Bool) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: blocksBluetoothMic ? "Bluetooth Mic Blocked" : "Microphone Locked",
                subtitle: reason,
                symbolName: "lock.shield.fill",
                accent: .blue,
                duration: 2.4
            )
        )
    }

    private func refreshMicMuteState(notify: Bool) {
        let newMuted: Bool
        if let inputID = defaultInputID {
            newMuted = audioController.isInputMuted(deviceID: inputID)
        } else {
            newMuted = false
        }
        if newMuted != isMicMuted {
            isMicMuted = newMuted
            if notify {
                onStateChange?()
            }
        }
    }

    private func installSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.configuration.isEnabled, self.configuration.muteOutputOnSleep else { return }
                let outputs = self.audioController.allDevices().filter(\.hasOutput)
                if let target = AudioControlPolicy.sleepMuteTarget(availableOutputs: outputs) {
                    _ = self.audioController.setOutputMuted(true, deviceID: target.id)
                }
            }
        }
    }

    private func removeSleepObserver() {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
    }

    private func reconcileHotkey() {
        let shortcut = configuration.isEnabled ? configuration.micMuteShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}

// MARK: - Shortcuts

public extension AudioControlUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle Microphone Mute",
                shortcut: Binding(
                    get: { self.configuration.micMuteShortcut },
                    set: { self.configuration.micMuteShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
