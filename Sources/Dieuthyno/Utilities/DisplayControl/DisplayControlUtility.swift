import AppKit
import CoreGraphics
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class DisplayControlUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.displayControl.configuration"

    public let descriptor = UtilityDescriptor(
        id: "display-control",
        name: "Display Control",
        shortName: "Displays",
        subtitle: "External monitor brightness & speaker volume",
        symbolName: "display"
    )

    public var requiresAccessibilityPermission: Bool {
        configuration.interceptsAnyMediaKey
    }

    public var onStateChange: (() -> Void)?
    public let permissionManager: AccessibilityPermissionManager

    public var configuration: DisplayControlConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            if isUpdatingProfileOnly {
                scheduleDebouncedPersistConfiguration()
                return
            }

            persistConfigurationImmediately()

            if configuration.isEnabled != oldValue.isEnabled {
                if !configuration.isEnabled {
                    softwareDimming.restoreAll()
                } else {
                    reapplySoftwareDimmingForActiveDisplays()
                }
            }
            if configuration.enableSoftwareDimmingFallback != oldValue.enableSoftwareDimmingFallback {
                reapplyFallbackModes()
            }
            if configuration.isEnabled != oldValue.isEnabled
                || configuration.interceptBrightnessKeys != oldValue.interceptBrightnessKeys
                || configuration.interceptVolumeKeys != oldValue.interceptVolumeKeys {
                reconcileMediaKeyTap()
            }
            if configuration.isEnabled != oldValue.isEnabled
                || configuration.syncWithBuiltInDisplay != oldValue.syncWithBuiltInDisplay {
                reconcileBuiltInSyncTask()
            }
            onStateChange?()
        }
    }

    public private(set) var externalDisplays: [ExternalDisplayState] = []
    public private(set) var isProbingDisplays: Bool = false
    public private(set) var isMediaKeyTapRunning: Bool = false

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<DisplayControlConfiguration>
    @ObservationIgnored
    private let ddcTransport = DDCTransport()
    @ObservationIgnored
    private let softwareDimming = SoftwareDimmingController()
    @ObservationIgnored
    private let mediaKeyTap = DisplayMediaKeyEventTap()
    @ObservationIgnored
    private let osdController = DisplayOSDController()
    @ObservationIgnored
    private let builtInReader = BuiltInBrightnessReader()
    @ObservationIgnored
    private let displayInfoReader = CoreDisplayInfoReader()
    @ObservationIgnored
    private var debounceScheduler = DDCDebounceScheduler(minimumIntervalSeconds: 0.04)
    @ObservationIgnored
    private var pendingFlushTasks: [DDCDebounceScheduler.Key: Task<Void, Never>] = [:]
    @ObservationIgnored
    private nonisolated(unsafe) var builtInSyncTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var persistConfigTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var reconfigDebounceTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var screenSleepObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var screenWakeObserver: NSObjectProtocol?
    @ObservationIgnored
    private var cachedBuiltInDisplayID: CGDirectDisplayID?
    @ObservationIgnored
    private var lastBuiltInBrightness: Double?
    @ObservationIgnored
    private var screensAreAsleep: Bool = false
    @ObservationIgnored
    private var isUpdatingProfileOnly: Bool = false
    @ObservationIgnored
    private var probeGeneration: UInt64 = 0
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var hasDisplayReconfigCallback: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if configuration.interceptsAnyMediaKey && !permissionManager.isTrusted {
            return .needsPermission("Accessibility access needed for media keys")
        }
        return .active
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled,
              configuration.showBrightnessInMenuBarWhenPinned,
              let first = externalDisplays.first
        else {
            return nil
        }
        return "\(Int((first.brightness * 100).rounded()))%"
    }

    public var isBusy: Bool { isProbingDisplays }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Display control off"
        }
        if isProbingDisplays {
            return "Detecting external displays…"
        }
        if externalDisplays.isEmpty {
            return "No external displays"
        }
        if externalDisplays.count == 1, let first = externalDisplays.first {
            let pct = Int((first.brightness * 100).rounded())
            return "\(first.name) · \(pct)%"
        }
        return "\(externalDisplays.count) external displays"
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        let configStore = CodableDefaultsStore<DisplayControlConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "DisplayControl"
        )
        self.configStore = configStore
        self.configuration = configStore.load(default: DisplayControlConfiguration())

        self.mediaKeyTap.onMediaKey = { [weak self] event in
            self?.handleMediaKey(event) ?? false
        }
        self.mediaKeyTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            self.isMediaKeyTapRunning = running
            self.onStateChange?()
        }
    }

    deinit {
        builtInSyncTask?.cancel()
        persistConfigTask?.cancel()
        reconfigDebounceTask?.cancel()
        if let screenSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(screenSleepObserver)
        }
        if let screenWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(screenWakeObserver)
        }
        if hasDisplayReconfigCallback {
            CGDisplayRemoveReconfigurationCallback(
                Self.displayReconfigurationCallback,
                Unmanaged.passUnretained(self).toOpaque()
            )
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        screensAreAsleep = false
        installDisplayReconfigCallback()
        installScreenSleepObservers()
        refreshDisplays()
        reconcileMediaKeyTap()
        reconcileBuiltInSyncTask()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        probeGeneration &+= 1
        flushPendingConfigurationPersistence()
        reconfigDebounceTask?.cancel()
        reconfigDebounceTask = nil
        stopBuiltInSyncTask()
        cancelAllPendingFlushes()
        removeScreenSleepObservers()
        removeDisplayReconfigCallback()
        mediaKeyTap.stop()
        osdController.cleanup()
        softwareDimming.restoreAll()
        ddcTransport.reset()
        isMediaKeyTapRunning = false
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        reconcileMediaKeyTap()
        onStateChange?()
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    /// Re-enumerates connected external displays and probes DDC/CI support asynchronously.
    public func refreshDisplays() {
        reconfigDebounceTask?.cancel()
        reconfigDebounceTask = nil
        cancelAllPendingFlushes()

        probeGeneration &+= 1
        let generation = probeGeneration

        let enumeration = Self.enumerateDisplays(
            savedProfiles: configuration.savedProfiles,
            allowSoftware: configuration.enableSoftwareDimmingFallback,
            infoReader: displayInfoReader
        )
        cachedBuiltInDisplayID = enumeration.builtInDisplayID
        externalDisplays = enumeration.externalDisplays
        isProbingDisplays = !enumeration.externalDisplays.isEmpty
        reconcileBuiltInSyncTask()
        onStateChange?()

        guard !enumeration.externalDisplays.isEmpty else {
            softwareDimming.restoreAll()
            return
        }

        ddcTransport.probeDisplays(enumeration.identities) { [weak self] probeResults in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.probeGeneration == generation else { return }
                self.applyProbeResults(probeResults)
            }
        }
    }

    public func setBrightness(_ value: Double, for displayID: CGDirectDisplayID, showOSD: Bool = false) {
        let clamped = min(max(value, 0), 1)
        guard let index = externalDisplays.firstIndex(where: { $0.id == displayID }) else { return }

        externalDisplays[index].brightness = clamped
        saveProfile(for: externalDisplays[index])

        let display = externalDisplays[index]
        switch display.controlMode {
        case .ddcHardware:
            let raw = DisplayControlEngine.rawVCPValue(fromNormalized: clamped, maxRaw: display.maxBrightnessRaw)
            scheduleDDCWrite(displayID: display.id, vcpCode: .brightness, value: raw)
        case .softwareGamma:
            softwareDimming.applyBrightness(clamped, to: display.id)
        case .unavailable:
            break
        }

        if showOSD && configuration.showOSD {
            osdController.show(
                symbolName: clamped <= 0.01 ? "sun.min" : "sun.max.fill",
                displayName: display.name,
                value: clamped,
                on: display.id
            )
        }
        onStateChange?()
    }

    public func setContrast(_ value: Double, for displayID: CGDirectDisplayID) {
        let clamped = min(max(value, 0), 1)
        guard let index = externalDisplays.firstIndex(where: { $0.id == displayID }) else { return }
        externalDisplays[index].contrast = clamped
        saveProfile(for: externalDisplays[index])

        let display = externalDisplays[index]
        if display.supportsDDC {
            let raw = DisplayControlEngine.rawVCPValue(fromNormalized: clamped, maxRaw: display.maxContrastRaw)
            scheduleDDCWrite(displayID: display.id, vcpCode: .contrast, value: raw)
        }
        onStateChange?()
    }

    public func setVolume(_ value: Double, for displayID: CGDirectDisplayID, showOSD: Bool = false) {
        let clamped = min(max(value, 0), 1)
        guard let index = externalDisplays.firstIndex(where: { $0.id == displayID }) else { return }
        let wasMuted = externalDisplays[index].isMuted
        let shouldUnmute = DisplayControlEngine.shouldUnmuteOnVolumeChange(wasMuted: wasMuted, newVolume: clamped)
        externalDisplays[index].volume = clamped
        if shouldUnmute {
            externalDisplays[index].isMuted = false
        }
        saveProfile(for: externalDisplays[index])

        let display = externalDisplays[index]
        if display.supportsDDC && display.supportsAudioVolume {
            let raw = DisplayControlEngine.rawVCPValue(fromNormalized: clamped, maxRaw: display.maxVolumeRaw)
            scheduleDDCWrite(displayID: display.id, vcpCode: .audioVolume, value: raw)
            if shouldUnmute {
                // MCCS 0x8D Audio Mute: 2 = unmuted
                ddcTransport.writeVCP(displayID: display.id, vcpCode: .audioMute, value: 2)
            }
        }

        if showOSD && configuration.showOSD {
            osdController.show(
                symbolName: clamped <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                displayName: display.name,
                value: clamped,
                isMuted: clamped <= 0.005,
                on: display.id
            )
        }
        onStateChange?()
    }

    public func toggleMute(for displayID: CGDirectDisplayID, showOSD: Bool = false) {
        guard let index = externalDisplays.firstIndex(where: { $0.id == displayID }) else { return }
        let nextMuted = !externalDisplays[index].isMuted
        externalDisplays[index].isMuted = nextMuted
        saveProfile(for: externalDisplays[index])

        let display = externalDisplays[index]
        if display.supportsDDC && display.supportsAudioVolume {
            let targetRaw: UInt16 = nextMuted
                ? 0
                : DisplayControlEngine.rawVCPValue(fromNormalized: display.volume, maxRaw: display.maxVolumeRaw)
            scheduleDDCWrite(displayID: display.id, vcpCode: .audioVolume, value: targetRaw)
            // MCCS 0x8D Audio Mute: 1 = muted, 2 = unmuted
            ddcTransport.writeVCP(displayID: display.id, vcpCode: .audioMute, value: nextMuted ? 1 : 2)
        }

        if showOSD && configuration.showOSD {
            osdController.show(
                symbolName: nextMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                displayName: display.name,
                value: nextMuted ? 0 : display.volume,
                isMuted: nextMuted,
                on: display.id
            )
        }
        onStateChange?()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            DisplayControlPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            DisplayControlSettingsView(utility: self)
        )
    }

    // MARK: - Media Keys

    private func handleMediaKey(_ event: DisplayMediaKeyEvent) -> Bool {
        guard configuration.isEnabled, !externalDisplays.isEmpty else {
            return false
        }

        switch event.kind {
        case .brightnessUp, .brightnessDown:
            guard configuration.interceptBrightnessKeys else { return false }
            let targets = targetExternalDisplays()
            guard !targets.isEmpty else { return false }
            let increasing = (event.kind == .brightnessUp)
            for display in targets where display.controlMode != .unavailable {
                let next = DisplayControlEngine.adjustedLevel(
                    current: display.brightness,
                    stepPercent: configuration.brightnessStepPercent,
                    increasing: increasing,
                    fineStep: event.fineStep
                )
                setBrightness(next, for: display.id, showOSD: true)
            }
            return true

        case .volumeUp, .volumeDown:
            guard configuration.interceptVolumeKeys else { return false }
            let targets = targetExternalDisplays().filter { $0.supportsDDC && $0.supportsAudioVolume }
            guard !targets.isEmpty else { return false }
            let increasing = (event.kind == .volumeUp)
            for display in targets {
                let next = DisplayControlEngine.adjustedLevel(
                    current: display.volume,
                    stepPercent: configuration.volumeStepPercent,
                    increasing: increasing,
                    fineStep: event.fineStep
                )
                setVolume(next, for: display.id, showOSD: true)
            }
            return true

        case .volumeMute:
            guard configuration.interceptVolumeKeys else { return false }
            let targets = targetExternalDisplays().filter { $0.supportsDDC && $0.supportsAudioVolume }
            guard !targets.isEmpty else { return false }
            for display in targets {
                toggleMute(for: display.id, showOSD: true)
            }
            return true
        }
    }

    private func targetExternalDisplays() -> [ExternalDisplayState] {
        switch configuration.mediaKeyTargetMode {
        case .allExternalDisplays:
            return externalDisplays
        case .displayUnderCursor:
            let mousePoint = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(mousePoint, $0.frame, false) }),
               let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                if CGDisplayIsBuiltin(screenNumber) != 0 {
                    // Cursor is on the built-in display: let macOS handle native keys directly.
                    return []
                }
                if let match = externalDisplays.first(where: { $0.id == screenNumber }) {
                    return [match]
                }
            }
            return []
        }
    }

    // MARK: - DDC Debouncing & Probing

    private func applyProbeResults(_ results: [CGDirectDisplayID: DDCDisplayProbeResult]) {
        isProbingDisplays = false
        for index in externalDisplays.indices {
            let id = externalDisplays[index].id
            guard let result = results[id] else { continue }

            externalDisplays[index].supportsDDC = result.supportsDDC
            externalDisplays[index].supportsAudioVolume = result.supportsDDC && result.supportsAudioVolume
            if result.supportsDDC {
                softwareDimming.restore(displayID: id)
                externalDisplays[index].controlMode = .ddcHardware
                if let b = result.brightness {
                    externalDisplays[index].maxBrightnessRaw = max(1, b.maxValue)
                    externalDisplays[index].brightness = b.normalizedFraction
                }
                if let c = result.contrast {
                    externalDisplays[index].maxContrastRaw = max(1, c.maxValue)
                    externalDisplays[index].contrast = c.normalizedFraction
                }
                if let muted = DisplayControlEngine.isMuted(fromAudioMuteReply: result.audioMute) {
                    externalDisplays[index].isMuted = muted
                }
                if result.supportsAudioVolume, let v = result.volume {
                    externalDisplays[index].maxVolumeRaw = max(1, v.maxValue)
                    externalDisplays[index].volume = DisplayControlEngine.probedVolume(
                        reading: v.normalizedFraction,
                        saved: externalDisplays[index].volume,
                        isMuted: externalDisplays[index].isMuted
                    )
                }
            } else {
                externalDisplays[index].controlMode = configuration.enableSoftwareDimmingFallback ? .softwareGamma : .unavailable
                if configuration.isEnabled && configuration.enableSoftwareDimmingFallback {
                    softwareDimming.applyBrightness(externalDisplays[index].brightness, to: id)
                } else {
                    softwareDimming.restore(displayID: id)
                }
            }
        }
        onStateChange?()
    }

    private func reapplyFallbackModes() {
        for index in externalDisplays.indices where !externalDisplays[index].supportsDDC {
            externalDisplays[index].controlMode = configuration.enableSoftwareDimmingFallback ? .softwareGamma : .unavailable
        }
        if configuration.enableSoftwareDimmingFallback {
            reapplySoftwareDimmingForActiveDisplays()
        } else {
            softwareDimming.restoreAll()
        }
    }

    private func reapplySoftwareDimmingForActiveDisplays() {
        guard configuration.isEnabled, configuration.enableSoftwareDimmingFallback else {
            softwareDimming.restoreAll()
            return
        }
        for display in externalDisplays where display.controlMode == .softwareGamma {
            softwareDimming.applyBrightness(display.brightness, to: display.id)
        }
    }

    private func scheduleDDCWrite(displayID: CGDirectDisplayID, vcpCode: DDCVCPCode, value: UInt16) {
        let now = ProcessInfo.processInfo.systemUptime
        let decision = debounceScheduler.enqueue(displayID: displayID, vcpCode: vcpCode, value: value, now: now)
        let key = DDCDebounceScheduler.Key(displayID: displayID, vcpCode: vcpCode)

        switch decision {
        case .sendNow(let immediateValue):
            pendingFlushTasks[key]?.cancel()
            pendingFlushTasks.removeValue(forKey: key)
            ddcTransport.writeVCP(displayID: displayID, vcpCode: vcpCode, value: immediateValue)

        case .deferUntil(let targetUptime):
            guard pendingFlushTasks[key] == nil else { return }
            let delayMs = max(10, Int(((targetUptime - now) * 1000).rounded()))
            pendingFlushTasks[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                self.pendingFlushTasks.removeValue(forKey: key)
                if let coalesced = self.debounceScheduler.flush(
                    displayID: displayID,
                    vcpCode: vcpCode,
                    now: ProcessInfo.processInfo.systemUptime
                ) {
                    self.ddcTransport.writeVCP(displayID: displayID, vcpCode: vcpCode, value: coalesced)
                }
            }
        }
    }

    private func cancelAllPendingFlushes() {
        for (_, task) in pendingFlushTasks {
            task.cancel()
        }
        pendingFlushTasks.removeAll()
        debounceScheduler.clearAll()
    }

    // MARK: - Built-in Display Sync

    private func reconcileBuiltInSyncTask() {
        let builtInID = cachedBuiltInDisplayID
        let shouldRun = isStarted
            && !screensAreAsleep
            && configuration.isEnabled
            && configuration.syncWithBuiltInDisplay
            && !externalDisplays.isEmpty
            && builtInID != nil

        if shouldRun, let builtInID {
            guard builtInSyncTask == nil else { return }
            lastBuiltInBrightness = builtInReader.readBrightness(for: builtInID)
            builtInSyncTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    guard let currentBuiltIn = self.builtInReader.readBrightness(for: builtInID) else { continue }
                    if let prev = self.lastBuiltInBrightness, abs(currentBuiltIn - prev) < 0.01 {
                        continue
                    }
                    let previous = self.lastBuiltInBrightness
                    self.lastBuiltInBrightness = currentBuiltIn
                    for display in self.externalDisplays where display.controlMode != .unavailable {
                        let target = DisplayControlEngine.syncedExternalBrightness(
                            builtInBrightness: currentBuiltIn,
                            previousBuiltIn: previous,
                            currentExternal: display.brightness
                        )
                        self.setBrightness(target, for: display.id, showOSD: false)
                    }
                }
            }
        } else {
            stopBuiltInSyncTask()
        }
    }

    private func stopBuiltInSyncTask() {
        builtInSyncTask?.cancel()
        builtInSyncTask = nil
        lastBuiltInBrightness = nil
    }

    // MARK: - Media Key Tap & Display Reconfiguration

    private func reconcileMediaKeyTap() {
        guard isStarted else { return }
        let shouldRun = configuration.isEnabled
            && configuration.interceptsAnyMediaKey
            && permissionManager.isTrusted

        if shouldRun {
            _ = mediaKeyTap.start()
        } else {
            mediaKeyTap.stop()
        }
    }

    private func installDisplayReconfigCallback() {
        guard !hasDisplayReconfigCallback else { return }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        if CGDisplayRegisterReconfigurationCallback(Self.displayReconfigurationCallback, userInfo) == .success {
            hasDisplayReconfigCallback = true
        }
    }

    private func removeDisplayReconfigCallback() {
        guard hasDisplayReconfigCallback else { return }
        hasDisplayReconfigCallback = false
        CGDisplayRemoveReconfigurationCallback(
            Self.displayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
    }

    private func installScreenSleepObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if screenSleepObserver == nil {
            screenSleepObserver = center.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.screensAreAsleep = true
                    self.reconcileBuiltInSyncTask()
                }
            }
        }
        if screenWakeObserver == nil {
            screenWakeObserver = center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.screensAreAsleep = false
                    self.reconcileBuiltInSyncTask()
                    self.reapplySoftwareDimmingForActiveDisplays()
                }
            }
        }
    }

    private func removeScreenSleepObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let screenSleepObserver {
            center.removeObserver(screenSleepObserver)
            self.screenSleepObserver = nil
        }
        if let screenWakeObserver {
            center.removeObserver(screenWakeObserver)
            self.screenWakeObserver = nil
        }
    }

    private func scheduleDisplayRefresh() {
        guard isStarted else { return }
        reconfigDebounceTask?.cancel()
        reconfigDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.isStarted else { return }
            self.reconfigDebounceTask = nil
            self.refreshDisplays()
        }
    }

    private nonisolated static let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo else { return }
        // Ignore beginConfigurationFlag; coalesce reconfiguration bursts once macOS settles.
        if flags.contains(.beginConfigurationFlag) { return }
        let utility = Unmanaged<DisplayControlUtility>.fromOpaque(userInfo).takeUnretainedValue()
        Task { @MainActor in
            utility.scheduleDisplayRefresh()
        }
    }

    // MARK: - Display Enumeration & Persistence

    private struct DisplayEnumeration {
        let builtInDisplayID: CGDirectDisplayID?
        let externalDisplays: [ExternalDisplayState]
        let identities: [DDCDisplayIdentity]
    }

    private static func enumerateDisplays(
        savedProfiles: [String: SavedDisplayProfile],
        allowSoftware: Bool,
        infoReader: CoreDisplayInfoReader
    ) -> DisplayEnumeration {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return DisplayEnumeration(builtInDisplayID: nil, externalDisplays: [], identities: [])
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return DisplayEnumeration(builtInDisplayID: nil, externalDisplays: [], identities: [])
        }

        let builtInID = ids.first { CGDisplayIsBuiltin($0) != 0 }

        let screenNamesByID: [CGDirectDisplayID: String] = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
                guard let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
                    return nil
                }
                return (number, screen.localizedName)
            }
        )

        var displays: [ExternalDisplayState] = []
        var identities: [DDCDisplayIdentity] = []
        for id in ids where CGDisplayIsBuiltin(id) == 0 {
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            let serial = CGDisplaySerialNumber(id)
            let unitNumber = CGDisplayUnitNumber(id)
            let name = screenNamesByID[id] ?? "External Display \(displays.count + 1)"
            let metadata = infoReader.readIdentityMetadata(for: id)
            let key = ExternalDisplayState.makeProfileKey(
                vendor: vendor,
                model: model,
                serial: serial,
                name: name,
                location: metadata.location
            )
            let saved = savedProfiles[key]
                ?? savedProfiles[ExternalDisplayState.makeProfileKey(vendor: vendor, model: model, serial: serial, name: name)]
                ?? SavedDisplayProfile()

            displays.append(
                ExternalDisplayState(
                    id: id,
                    profileKey: key,
                    name: name,
                    vendorNumber: vendor,
                    modelNumber: model,
                    serialNumber: serial,
                    supportsDDC: false,
                    supportsAudioVolume: false,
                    controlMode: allowSoftware ? .softwareGamma : .unavailable,
                    brightness: saved.brightness,
                    contrast: saved.contrast,
                    volume: saved.volume,
                    isMuted: saved.isMuted
                )
            )
            identities.append(
                DDCDisplayIdentity(
                    displayID: id,
                    vendorNumber: vendor,
                    modelNumber: model,
                    serialNumber: serial,
                    unitNumber: unitNumber,
                    name: name,
                    location: metadata.location,
                    edid: metadata.edid
                )
            )
        }
        return DisplayEnumeration(
            builtInDisplayID: builtInID,
            externalDisplays: displays,
            identities: identities
        )
    }

    private func saveProfile(for display: ExternalDisplayState) {
        isUpdatingProfileOnly = true
        defer { isUpdatingProfileOnly = false }
        configuration.savedProfiles[display.profileKey] = SavedDisplayProfile(
            brightness: display.brightness,
            contrast: display.contrast,
            volume: display.volume,
            isMuted: display.isMuted
        )
    }

    private func scheduleDebouncedPersistConfiguration() {
        persistConfigTask?.cancel()
        persistConfigTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.persistConfigTask = nil
            self.persistConfiguration()
        }
    }

    private func persistConfigurationImmediately() {
        persistConfigTask?.cancel()
        persistConfigTask = nil
        persistConfiguration()
    }

    private func flushPendingConfigurationPersistence() {
        guard persistConfigTask != nil else { return }
        persistConfigTask?.cancel()
        persistConfigTask = nil
        persistConfiguration()
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }
}
