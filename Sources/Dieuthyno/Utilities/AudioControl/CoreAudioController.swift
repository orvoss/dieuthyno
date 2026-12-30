import AudioToolbox
import CoreAudio
import Foundation
import DieuthynoCore

/// Event-driven macOS CoreAudio hardware controller (zero polling).
/// Manages device enumeration, default output/input switching, global mic/output mute,
/// and property listener callbacks for hot-plugging and routing changes.
@MainActor
public final class CoreAudioController {
    public var onDevicesChanged: (() -> Void)?
    public var onDefaultOutputChanged: (() -> Void)?
    public var onOutputDataSourceChanged: (() -> Void)?
    public var onDefaultInputChanged: (() -> Void)?
    public var onInputMuteStateChanged: (() -> Void)?

    private var isStarted: Bool = false
    private nonisolated(unsafe) var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    private nonisolated(unsafe) var watchedOutputDeviceID: AudioDeviceID?
    private nonisolated(unsafe) var outputDataSourceListenerBlock: AudioObjectPropertyListenerBlock?

    private nonisolated(unsafe) var watchedInputDeviceID: AudioDeviceID?
    private nonisolated(unsafe) var inputMuteListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var inputVolumeListenerBlock: AudioObjectPropertyListenerBlock?

    /// Remembers pre-mute volume scalar per device UID for microphones/outputs that lack hardware mute.
    private var savedInputVolumeByUID: [String: Float32] = [:]

    public init() {}

    deinit {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        if let deviceID = watchedOutputDeviceID, let block = outputDataSourceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
        }
        if let deviceID = watchedInputDeviceID {
            if let block = inputMuteListenerBlock {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: kAudioObjectPropertyElementWildcard
                )
                AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            }
            if let block = inputVolumeListenerBlock {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: kAudioObjectPropertyElementWildcard
                )
                AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            }
        }
        if let block = devicesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
        }
        if let block = defaultOutputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
        }
        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installSystemListeners()
        attachOutputDeviceListeners(deviceID: defaultOutputDeviceID())
        attachInputDeviceListeners(deviceID: defaultInputDeviceID())
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        detachOutputDeviceListeners()
        detachInputDeviceListeners()
        removeSystemListeners()
    }

    // MARK: - Device Enumeration

    public func allDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { buildDeviceInfo(for: $0) }
    }

    public func defaultOutputDeviceID() -> AudioDeviceID? {
        readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    public func defaultInputDeviceID() -> AudioDeviceID? {
        readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    @discardableResult
    public func setDefaultOutput(deviceID: AudioDeviceID) -> Bool {
        let ok = writeDefaultDeviceID(deviceID, selector: kAudioHardwarePropertyDefaultOutputDevice)
        if ok && isStarted {
            attachOutputDeviceListeners(deviceID: deviceID)
        }
        return ok
    }

    @discardableResult
    public func setDefaultInput(deviceID: AudioDeviceID) -> Bool {
        let ok = writeDefaultDeviceID(deviceID, selector: kAudioHardwarePropertyDefaultInputDevice)
        if ok && isStarted {
            attachInputDeviceListeners(deviceID: deviceID)
        }
        return ok
    }

    // MARK: - Input / Output Mute

    public func isInputMuted(deviceID: AudioDeviceID) -> Bool {
        if let hwMute = readMute(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput) {
            // A read-only "unmuted" says nothing: `setInputMuted` falls back to volume on such devices.
            if hwMute || isMuteSettable(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput) {
                return hwMute
            }
        }
        if let vol = readVolume(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput) {
            return vol <= 0.001
        }
        return false
    }

    @discardableResult
    public func setInputMuted(_ muted: Bool, deviceID: AudioDeviceID, uid: String?) -> Bool {
        if setMute(muted, deviceID: deviceID, scope: kAudioDevicePropertyScopeInput) {
            return true
        }
        // Fallback: adjust scalar input volume and remember previous volume for unmuting.
        let key = uid ?? String(deviceID)
        if muted {
            if let current = readVolume(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput), current > 0.01 {
                savedInputVolumeByUID[key] = current
            }
            return setVolume(0.0, deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
        } else {
            let restore = savedInputVolumeByUID[key] ?? 0.75
            return setVolume(max(0.1, restore), deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
        }
    }

    public func isOutputMuted(deviceID: AudioDeviceID) -> Bool {
        if let hwMute = readMute(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput) {
            // As with inputs, a read-only "unmuted" says nothing about a volume-based mute.
            if hwMute || isMuteSettable(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput) {
                return hwMute
            }
        }
        if let vol = readVolume(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput) {
            return vol <= 0.001
        }
        return false
    }

    @discardableResult
    public func setOutputMuted(_ muted: Bool, deviceID: AudioDeviceID) -> Bool {
        if setMute(muted, deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput) {
            return true
        }
        if muted {
            return setVolume(0.0, deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput)
        }
        return false
    }

    // MARK: - System Listeners

    private func installSystemListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.attachOutputDeviceListeners(deviceID: self.defaultOutputDeviceID())
                self.attachInputDeviceListeners(deviceID: self.defaultInputDeviceID())
                self.onDevicesChanged?()
            }
        }
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObject, &devAddr, DispatchQueue.main, devBlock) == noErr {
            devicesListenerBlock = devBlock
        }

        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.attachOutputDeviceListeners(deviceID: self.defaultOutputDeviceID())
                self.onDefaultOutputChanged?()
            }
        }
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObject, &outAddr, DispatchQueue.main, outBlock) == noErr {
            defaultOutputListenerBlock = outBlock
        }

        let inBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.attachInputDeviceListeners(deviceID: self.defaultInputDeviceID())
                self.onDefaultInputChanged?()
            }
        }
        var inAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObject, &inAddr, DispatchQueue.main, inBlock) == noErr {
            defaultInputListenerBlock = inBlock
        }
    }

    private func removeSystemListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let block = devicesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            devicesListenerBlock = nil
        }

        if let block = defaultOutputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            defaultOutputListenerBlock = nil
        }

        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            defaultInputListenerBlock = nil
        }
    }

    private func attachOutputDeviceListeners(deviceID: AudioDeviceID?) {
        if watchedOutputDeviceID == deviceID {
            return
        }
        detachOutputDeviceListeners()
        guard let deviceID, deviceID != kAudioObjectUnknown else { return }

        var dataSourceAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &dataSourceAddr) else {
            return
        }

        let dataSourceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.onOutputDataSourceChanged?()
            }
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &dataSourceAddr, DispatchQueue.main, dataSourceBlock) == noErr {
            watchedOutputDeviceID = deviceID
            outputDataSourceListenerBlock = dataSourceBlock
        }
    }

    private func detachOutputDeviceListeners() {
        guard let deviceID = watchedOutputDeviceID else { return }
        if let block = outputDataSourceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            outputDataSourceListenerBlock = nil
        }
        watchedOutputDeviceID = nil
    }

    private func attachInputDeviceListeners(deviceID: AudioDeviceID?) {
        if watchedInputDeviceID == deviceID {
            return
        }
        detachInputDeviceListeners()
        guard let deviceID, deviceID != kAudioObjectUnknown else { return }
        watchedInputDeviceID = deviceID

        let muteBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.onInputMuteStateChanged?()
            }
        }
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementWildcard
        )
        if AudioObjectAddPropertyListenerBlock(deviceID, &muteAddr, DispatchQueue.main, muteBlock) == noErr {
            inputMuteListenerBlock = muteBlock
        }

        let volBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.onInputMuteStateChanged?()
            }
        }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementWildcard
        )
        if AudioObjectAddPropertyListenerBlock(deviceID, &volAddr, DispatchQueue.main, volBlock) == noErr {
            inputVolumeListenerBlock = volBlock
        }
    }

    private func detachInputDeviceListeners() {
        guard let deviceID = watchedInputDeviceID else { return }
        if let block = inputMuteListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementWildcard
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            inputMuteListenerBlock = nil
        }
        if let block = inputVolumeListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementWildcard
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            inputVolumeListenerBlock = nil
        }
        watchedInputDeviceID = nil
    }

    // MARK: - Low-Level CoreAudio Property Helpers

    private func buildDeviceInfo(for deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        if let isAlive = readUInt32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyDeviceIsAlive,
            scope: kAudioObjectPropertyScopeGlobal
        ), isAlive == 0 {
            return nil
        }

        guard let uid = readCFStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID),
              let name = readCFStringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName),
              !uid.isEmpty,
              !name.isEmpty
        else {
            return nil
        }

        let inputChannels = channelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
        let outputChannels = channelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput)
        guard inputChannels > 0 || outputChannels > 0 else {
            return nil
        }

        let transportFourCC = readUInt32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            scope: kAudioObjectPropertyScopeGlobal
        ) ?? 0
        let transportType = AudioTransportType(coreAudioFourCC: transportFourCC)

        let outputDataSource: UInt32? = outputChannels > 0
            ? readUInt32Property(
                deviceID: deviceID,
                selector: kAudioDevicePropertyDataSource,
                scope: kAudioDevicePropertyScopeOutput
            )
            : nil

        var isHeadphoneOutput = transportType.isBluetooth && outputChannels > 0
        var isBuiltInSpeaker = false
        if transportType == .builtIn && outputChannels > 0 {
            let loweredName = name.lowercased()
            if outputDataSource == AudioDeviceInfo.headphoneDataSourceFourCC || (outputDataSource == nil && loweredName.contains("headphone")) {
                isHeadphoneOutput = true
            } else if outputDataSource == AudioDeviceInfo.internalSpeakerDataSourceFourCC
                || loweredName.contains("speaker")
                || outputDataSource == nil {
                isBuiltInSpeaker = true
            } else if loweredName.contains("headphone") {
                isHeadphoneOutput = true
            }
        }

        let isBuiltInMic = transportType == .builtIn && inputChannels > 0

        return AudioDeviceInfo(
            id: deviceID,
            uid: uid,
            name: name,
            transportType: transportType,
            hasInput: inputChannels > 0,
            hasOutput: outputChannels > 0,
            isBuiltInSpeaker: isBuiltInSpeaker,
            isBuiltInMic: isBuiltInMic,
            isHeadphoneOutput: isHeadphoneOutput,
            outputDataSource: outputDataSource
        )
    }

    private func readDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    private func writeDefaultDeviceID(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &mutableID
        ) == noErr
    }

    /// Reads a `CFString` property safely using `Unmanaged<CFString>?` so CoreAudio's retained
    /// string is released properly without ARC over-release.
    private func readCFStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedString) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfString = unmanagedString?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    private func readUInt32Property(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func readMute(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool? {
        for element in [AudioObjectPropertyElement(kAudioObjectPropertyElementMain), 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr {
                return value != 0
            }
        }
        return nil
    }

    private func isMuteSettable(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        [AudioObjectPropertyElement(kAudioObjectPropertyElementMain), 1, 2].contains { element in
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { return false }
            var isSettable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr && isSettable.boolValue
        }
    }

    private func setMute(_ muted: Bool, deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var succeeded = false
        for element in [AudioObjectPropertyElement(kAudioObjectPropertyElementMain), 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var isSettable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr, isSettable.boolValue else {
                continue
            }
            var value: UInt32 = muted ? 1 : 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr {
                succeeded = true
                if element == kAudioObjectPropertyElementMain {
                    return true
                }
            }
        }
        return succeeded
    }

    private func readVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Float32? {
        for element in [AudioObjectPropertyElement(kAudioObjectPropertyElementMain), 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr {
                return value
            }
        }
        return nil
    }

    private func setVolume(_ volume: Float32, deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        let clamped = min(max(volume, 0), 1)
        var succeeded = false
        for element in [AudioObjectPropertyElement(kAudioObjectPropertyElementMain), 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var isSettable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr, isSettable.boolValue else {
                continue
            }
            var value = clamped
            let size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr {
                succeeded = true
                if element == kAudioObjectPropertyElementMain {
                    return true
                }
            }
        }
        return succeeded
    }
}
