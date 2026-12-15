import AppKit
import CoreBluetooth
import Darwin
import Foundation
import IOBluetooth
import IOKit
import DieuthynoCore

/// Event-driven platform bridge to macOS `IOBluetooth`, `CoreBluetooth` authorization,
/// and read-only `IORegistry` HID battery telemetry.
final class BluetoothBridge: NSObject, @unchecked Sendable {
    private static let bluetoothSettingsURL = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!
    private static let bluetoothPrivacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!
    private static let bluetoothPlistPath = "/Library/Preferences/com.apple.Bluetooth.plist"
    private static let frameworkPath = "/System/Library/Frameworks/IOBluetooth.framework/Versions/Current/IOBluetooth"

    private typealias GetControllerPowerStateFunc = @convention(c) () -> Int32
    private typealias SetControllerPowerStateFunc = @convention(c) (Int32) -> Void

    private static let blueutilCandidates = [
        "/opt/homebrew/bin/blueutil",
        "/usr/local/bin/blueutil"
    ]

    /// Invoked on the main actor when a Bluetooth device connects/disconnects or power state changes.
    /// Parameters: `(eventDeviceName, didConnect)` when caused by a device event, or `(nil, false)` for general refresh.
    var onEventReceived: (@MainActor @Sendable (_ deviceName: String?, _ didConnect: Bool?) -> Void)?

    private let notificationLock = NSLock()
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var powerObservers: [NSObjectProtocol] = []
    private var distributedPowerObservers: [NSObjectProtocol] = []
    private var isMonitoring: Bool = false

    deinit {
        stopMonitoring()
    }

    // MARK: - Authorization & System Settings

    func currentAuthorizationState() -> BluetoothAuthorizationState {
        switch CBManager.authorization {
        case .notDetermined:
            return .notDetermined
        case .allowedAlways:
            return .allowed
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .notDetermined
        }
    }

    @MainActor
    func openBluetoothSettings() {
        NSWorkspace.shared.open(Self.bluetoothSettingsURL)
    }

    @MainActor
    func openBluetoothPrivacySettings() {
        NSWorkspace.shared.open(Self.bluetoothPrivacyURL)
    }

    // MARK: - Event-Driven Monitoring

    @MainActor
    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleDeviceConnected(_:device:))
        )

        attachDisconnectNotificationsForCurrentlyConnectedDevices()
        installPowerObservers()
    }

    func stopMonitoring() {
        guard isMonitoring else { return }
        isMonitoring = false

        connectNotification?.unregister()
        connectNotification = nil

        notificationLock.lock()
        let activeDisconnects = Array(disconnectNotifications.values)
        disconnectNotifications.removeAll()
        notificationLock.unlock()

        for notification in activeDisconnects {
            notification.unregister()
        }

        let nc = NotificationCenter.default
        for observer in powerObservers {
            nc.removeObserver(observer)
        }
        powerObservers.removeAll()

        let dnc = DistributedNotificationCenter.default()
        for observer in distributedPowerObservers {
            dnc.removeObserver(observer)
        }
        distributedPowerObservers.removeAll()
    }

    // MARK: - Snapshot & Power Control

    /// Reads current power state without triggering a Bluetooth TCC prompt.
    func readLightweightPowerState() -> Bool? {
        Self.readControllerPowerStateViaDlsym()
    }

    /// Reads full Bluetooth host controller state, paired devices, and merged battery telemetry.
    func fetchSnapshot(pinnedAddress: String?) -> BluetoothSnapshot {
        let auth = currentAuthorizationState()
        if auth.needsUserPermissionSettings {
            return BluetoothSnapshot(
                isHardwareAvailable: true,
                isPoweredOn: Self.readControllerPowerStateViaDlsym() ?? false,
                authorization: auth,
                controllerAddress: nil,
                devices: [],
                lastUpdatedAt: Date()
            )
        }

        let hostController: IOBluetoothHostController? = IOBluetoothHostController.default()
        let dlsymPower = Self.readControllerPowerStateViaDlsym()
        let isHardwareAvailable = hostController != nil || dlsymPower != nil
        let isPoweredOn: Bool
        if let controller = hostController {
            isPoweredOn = controller.powerState == kBluetoothHCIPowerStateON
        } else {
            isPoweredOn = dlsymPower ?? false
        }

        let rawControllerAddress: String? = hostController?.addressAsString()
        let controllerAddress = rawControllerAddress.map(BluetoothDevicePolicy.normalizeAddress)

        let ioRegistryReadings = Self.readIORegistryBatteryReadings()
        let plistBatteries = Self.readBluetoothPlistCache()

        let rawPaired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var mappedDevices: [BluetoothDeviceInfo] = []
        mappedDevices.reserveCapacity(rawPaired.count)

        for device in rawPaired {
            let rawAddress: String? = device.addressString
            guard let rawAddress, !rawAddress.isEmpty else { continue }
            let normalizedAddress = BluetoothDevicePolicy.normalizeAddress(rawAddress)
            let rawName: String? = device.name
            let fallbackName: String? = device.nameOrAddress
            let name = (rawName?.isEmpty == false ? rawName : nil)
                ?? (fallbackName?.isEmpty == false ? fallbackName : nil)
                ?? normalizedAddress.uppercased()
            let connected = device.isConnected()
            let paired = device.isPaired()
            let favorite = device.isFavorite()
            let major = UInt32(device.deviceClassMajor)
            let minor = UInt32(device.deviceClassMinor)

            let rawRSSI = Int(device.rawRSSI())
            let rssi: Int? = (connected && rawRSSI < 0 && rawRSSI >= -120) ? rawRSSI : nil

            let battery: BluetoothBatteryInfo?
            if connected {
                let ioBTBattery = Self.readIOBluetoothBattery(from: device)
                battery = BluetoothDevicePolicy.mergeBatteryReadings(
                    ioBluetoothBattery: ioBTBattery,
                    ioRegistryByAddress: ioRegistryReadings.byAddress,
                    ioRegistryByProductName: ioRegistryReadings.byProductName,
                    plistCacheByAddress: plistBatteries,
                    deviceAddress: normalizedAddress,
                    deviceName: name
                )
            } else {
                battery = nil
            }

            mappedDevices.append(
                BluetoothDeviceInfo(
                    address: normalizedAddress,
                    name: name,
                    isConnected: connected,
                    isPaired: paired,
                    isFavorite: favorite,
                    rssi: rssi,
                    battery: battery,
                    majorClass: major,
                    minorClass: minor
                )
            )
        }

        let sorted = BluetoothDevicePolicy.sortDevices(mappedDevices, pinnedAddress: pinnedAddress)
        let refreshedAuth = currentAuthorizationState()

        return BluetoothSnapshot(
            isHardwareAvailable: isHardwareAvailable,
            isPoweredOn: isPoweredOn,
            authorization: refreshedAuth,
            controllerAddress: controllerAddress,
            devices: sorted,
            lastUpdatedAt: Date()
        )
    }

    func setBluetoothPower(enabled: Bool) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            if Self.setControllerPowerStateViaDlsym(enabled: enabled) {
                // Give the Bluetooth daemon a brief moment to settle before reading back state.
                try? await Task.sleep(for: .milliseconds(450))
                return true
            }
            return Self.setControllerPowerStateViaBlueutil(enabled: enabled)
        }.value
    }

    /// Connects or disconnects a paired device off the main actor so synchronous IOBluetooth calls never stall UI.
    func setDeviceConnection(address: String, connect: Bool) async -> Result<Void, Error> {
        let normalizedTarget = BluetoothDevicePolicy.normalizeAddress(address)
        return await Task.detached(priority: .userInitiated) {
            let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
            guard let target = paired.first(where: {
                let addr: String? = $0.addressString
                guard let addr, !addr.isEmpty else { return false }
                return BluetoothDevicePolicy.normalizeAddress(addr) == normalizedTarget
            }) else {
                return .failure(BluetoothBridgeError.deviceNotFound)
            }

            let status: IOReturn
            if connect {
                status = target.openConnection()
            } else {
                status = target.closeConnection()
            }

            if status == kIOReturnSuccess {
                return .success(())
            }
            let verb = connect ? "connect to" : "disconnect"
            let deviceName: String? = target.name
            return .failure(BluetoothBridgeError.operationFailed("Could not \(verb) \(deviceName ?? "device")"))
        }.value
    }

    // MARK: - Objective-C IOBluetooth Callbacks

    @objc private func handleDeviceConnected(
        _ notification: IOBluetoothUserNotification?,
        device: IOBluetoothDevice?
    ) {
        let deviceName: String? = device?.name
        let rawAddress: String? = device?.addressString
        if let device, let rawAddress, !rawAddress.isEmpty {
            let key = BluetoothDevicePolicy.normalizeAddress(rawAddress)
            notificationLock.lock()
            let alreadyRegistered = disconnectNotifications[key] != nil
            notificationLock.unlock()
            if !alreadyRegistered,
               let disconnectNote = device.register(
                   forDisconnectNotification: self,
                   selector: #selector(handleDeviceDisconnected(_:device:))
               )
            {
                notificationLock.lock()
                disconnectNotifications[key] = disconnectNote
                notificationLock.unlock()
            }
        }
        let callback = onEventReceived
        Task { @MainActor in
            callback?(deviceName, true)
        }
    }

    @objc private func handleDeviceDisconnected(
        _ notification: IOBluetoothUserNotification?,
        device: IOBluetoothDevice?
    ) {
        let deviceName: String? = device?.name
        let rawAddress: String? = device?.addressString
        if let rawAddress, !rawAddress.isEmpty {
            let key = BluetoothDevicePolicy.normalizeAddress(rawAddress)
            notificationLock.lock()
            let removed = disconnectNotifications.removeValue(forKey: key)
            notificationLock.unlock()
            removed?.unregister()
        } else {
            notification?.unregister()
        }
        let callback = onEventReceived
        Task { @MainActor in
            callback?(deviceName, false)
        }
    }

    // MARK: - Private Monitoring Helpers

    private func attachDisconnectNotificationsForCurrentlyConnectedDevices() {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        for device in paired where device.isConnected() {
            let rawAddress: String? = device.addressString
            guard let rawAddress, !rawAddress.isEmpty else { continue }
            let key = BluetoothDevicePolicy.normalizeAddress(rawAddress)
            notificationLock.lock()
            let exists = disconnectNotifications[key] != nil
            notificationLock.unlock()
            guard !exists else { continue }
            if let note = device.register(
                forDisconnectNotification: self,
                selector: #selector(handleDeviceDisconnected(_:device:))
            ) {
                notificationLock.lock()
                disconnectNotifications[key] = note
                notificationLock.unlock()
            }
        }
    }

    private func installPowerObservers() {
        let names = [
            NSNotification.Name("IOBluetoothHostControllerPoweredOnNotification"),
            NSNotification.Name("IOBluetoothHostControllerPoweredOffNotification")
        ]

        let nc = NotificationCenter.default
        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let callback = self?.onEventReceived
                Task { @MainActor in
                    callback?(nil, nil)
                }
            }
            powerObservers.append(obs)
        }

        let dnc = DistributedNotificationCenter.default()
        for name in names {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let callback = self?.onEventReceived
                Task { @MainActor in
                    callback?(nil, nil)
                }
            }
            distributedPowerObservers.append(obs)
        }
    }

    // MARK: - Private Power & Telemetry Helpers

    private static func readControllerPowerStateViaDlsym() -> Bool? {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState") else { return nil }
        let fn = unsafeBitCast(sym, to: GetControllerPowerStateFunc.self)
        return fn() != 0
    }

    private static func setControllerPowerStateViaDlsym(enabled: Bool) -> Bool {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else { return false }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") else { return false }
        let fn = unsafeBitCast(sym, to: SetControllerPowerStateFunc.self)
        fn(enabled ? 1 : 0)
        return true
    }

    private static func setControllerPowerStateViaBlueutil(enabled: Bool) -> Bool {
        let fm = FileManager.default
        guard let binary = blueutilCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["--power", enabled ? "1" : "0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Reads optional runtime battery selectors from `IOBluetoothDevice` safely via `responds(to:)`.
    private static func readIOBluetoothBattery(from device: IOBluetoothDevice) -> BluetoothBatteryInfo? {
        func readPositivePercent(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let number = device.value(forKey: key) as? NSNumber
            else {
                return nil
            }
            let value = number.intValue
            return (1...100).contains(value) ? value : nil
        }

        let single = readPositivePercent("batteryPercentSingle") ?? readPositivePercent("batteryPercentCombined")
        let left = readPositivePercent("batteryPercentLeft")
        let right = readPositivePercent("batteryPercentRight")
        let caseVal = readPositivePercent("batteryPercentCase")

        let info = BluetoothBatteryInfo(
            singlePercent: single,
            leftPercent: left,
            rightPercent: right,
            casePercent: caseVal
        )
        return info.hasAnyReading ? info : nil
    }

    /// Reads connected Apple/HID peripheral battery percentages from IORegistry (`AppleDeviceManagementHIDEventService`).
    private static func readIORegistryBatteryReadings() -> (byAddress: [String: Int], byProductName: [String: Int]) {
        var byAddress: [String: Int] = [:]
        var byProductName: [String: Int] = [:]

        guard let matching = IOServiceMatching("AppleDeviceManagementHIDEventService") else {
            return (byAddress, byProductName)
        }

        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard status == KERN_SUCCESS, iterator != 0 else {
            return (byAddress, byProductName)
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            guard let rawPercent = readIORegistryProperty(service, key: "BatteryPercent") as? NSNumber else {
                continue
            }
            let percent = rawPercent.intValue
            guard (0...100).contains(percent) else { continue }

            if let rawAddr = readIORegistryProperty(service, key: "DeviceAddress") as? String,
               !rawAddr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                byAddress[BluetoothDevicePolicy.normalizeAddress(rawAddr)] = percent
            }

            if let rawProduct = readIORegistryProperty(service, key: "Product") as? String {
                let key = rawProduct.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !key.isEmpty {
                    byProductName[key] = percent
                }
            }
        }

        return (byAddress, byProductName)
    }

    private static func readIORegistryProperty(_ service: io_registry_entry_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    private static func readBluetoothPlistCache() -> [String: BluetoothBatteryInfo] {
        guard let data = FileManager.default.contents(atPath: bluetoothPlistPath) else {
            return [:]
        }
        return BluetoothDevicePolicy.parseBluetoothPlistCache(data: data)
    }
}

enum BluetoothBridgeError: LocalizedError {
    case deviceNotFound
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .deviceNotFound:
            return "Paired Bluetooth device not found"
        case .operationFailed(let message):
            return message
        }
    }
}
