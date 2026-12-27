import Darwin
import Foundation
import IOKit
import DieuthynoCore

/// Manages macOS mouse pointer sensitivity and linear (zero-acceleration) tracking using
/// dynamically loaded IOKit HID system APIs and macOS 14+ linear mouse preferences.
///
/// Snapshots the user's pre-existing system acceleration settings before applying custom values
/// and restores them cleanly whenever `.systemDefault` is selected or Mouse Fix is disabled.
@MainActor
public final class MousePointerController {
    public private(set) var lastStatusDescription: String = "Using macOS system pointer settings"
    public private(set) var hasAppliedCustomSettings: Bool = false

    private let snapshotStore: PointerSnapshotStore

    public init(defaults: UserDefaults = .standard) {
        self.snapshotStore = PointerSnapshotStore(defaults: defaults)
    }

    public func apply(configuration: MouseFixConfiguration) {
        guard configuration.isEnabled, configuration.pointerMode == .custom else {
            restoreSystemDefaultsIfNeeded()
            return
        }

        // Saved before any change below, and reused if an earlier run never restored it.
        _ = snapshotStore.pendingOrCapture { Self.captureSystemSnapshot() }

        let sensitivity = MouseFixConfiguration.clampPointerSensitivity(configuration.pointerSensitivity)
        let disableAccel = configuration.disablePointerAcceleration

        // 1. Update macOS 14+ global linear mouse preference (`com.apple.mouse.linear`).
        _ = Self.writeLinearPreference(disableAccel)

        // 2. Apply live via IOHIDEventSystemClient to all connected external mouse services.
        // On macOS 14+, `HIDUseLinearScalingMouseAcceleration = 1` enables native linear scaling
        // while keeping the positive `HIDMouseAcceleration` speed slider active.
        let updatedServices = Self.applyViaHIDEventSystemClient(
            accelerationValue: sensitivity,
            useLinearScaling: disableAccel
        )

        // 3. Apply positive speed via IOHIDSetAccelerationWithKey so legacy listeners stay aligned
        // without clobbering linear sensitivity with -1.0.
        let appliedLegacy = Self.setSystemMouseAcceleration(sensitivity)

        hasAppliedCustomSettings = true

        let speedLabel = String(format: "%.2g×", sensitivity)
        let curveLabel = disableAccel ? "Linear (no acceleration)" : "Accelerated"
        if updatedServices > 0 || appliedLegacy {
            lastStatusDescription = "Active (\(speedLabel) · \(curveLabel))"
        } else {
            lastStatusDescription = "Preference saved (\(speedLabel) · \(curveLabel))"
        }
    }

    public func restoreSystemDefaultsIfNeeded() {
        let pending = snapshotStore.pending
        guard hasAppliedCustomSettings || pending != nil else {
            lastStatusDescription = "Using macOS system pointer settings"
            return
        }

        let restored: Bool
        if let snapshot = pending {
            if snapshot.linearPreferenceExisted {
                restored = Self.writeLinearPreference(snapshot.linearPreferenceValue)
            } else {
                restored = Self.removeLinearPreference()
            }

            if let originalAccel = snapshot.mouseAcceleration {
                _ = Self.setSystemMouseAcceleration(originalAccel)
                _ = Self.applyViaHIDEventSystemClient(
                    accelerationValue: originalAccel,
                    useLinearScaling: snapshot.linearPreferenceExisted && snapshot.linearPreferenceValue
                )
            }
        } else {
            restored = Self.removeLinearPreference()
            _ = Self.setSystemMouseAcceleration(1.0)
            _ = Self.applyViaHIDEventSystemClient(accelerationValue: 1.0, useLinearScaling: false)
        }

        hasAppliedCustomSettings = false
        if restored {
            snapshotStore.clear()
        }
        lastStatusDescription = "Using macOS system pointer settings"
    }

    // MARK: - Dynamic IOKit Bridge (No Private Headers Required)

    private struct IOKitSymbols: @unchecked Sendable {
        typealias NXOpenEventStatusFn = @convention(c) () -> UInt32
        typealias NXCloseEventStatusFn = @convention(c) (UInt32) -> Void
        typealias IOHIDGetAccelerationWithKeyFn = @convention(c) (UInt32, CFString, UnsafeMutablePointer<Double>) -> Int32
        typealias IOHIDSetAccelerationWithKeyFn = @convention(c) (UInt32, CFString, Double) -> Int32

        typealias CreateClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
        typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
        typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
        typealias CopyPropertyFn = @convention(c) (UnsafeRawPointer, CFString) -> UnsafeRawPointer?
        typealias SetPropertyFn = @convention(c) (UnsafeRawPointer, CFString, UnsafeRawPointer) -> DarwinBoolean

        let openEventStatus: NXOpenEventStatusFn?
        let closeEventStatus: NXCloseEventStatusFn?
        let getAccelerationWithKey: IOHIDGetAccelerationWithKeyFn?
        let setAccelerationWithKey: IOHIDSetAccelerationWithKeyFn?
        let createClient: CreateClientFn?
        let setMatching: SetMatchingFn?
        let copyServices: CopyServicesFn?
        let copyServiceProperty: CopyPropertyFn?
        let setServiceProperty: SetPropertyFn?

        static let shared = IOKitSymbols()

        private init() {
            guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
                openEventStatus = nil
                closeEventStatus = nil
                getAccelerationWithKey = nil
                setAccelerationWithKey = nil
                createClient = nil
                setMatching = nil
                copyServices = nil
                copyServiceProperty = nil
                setServiceProperty = nil
                return
            }

            openEventStatus = Self.resolve(handle, "NXOpenEventStatus")
            closeEventStatus = Self.resolve(handle, "NXCloseEventStatus")
            getAccelerationWithKey = Self.resolve(handle, "IOHIDGetAccelerationWithKey")
            setAccelerationWithKey = Self.resolve(handle, "IOHIDSetAccelerationWithKey")
            createClient = Self.resolve(handle, "IOHIDEventSystemClientCreate")
            setMatching = Self.resolve(handle, "IOHIDEventSystemClientSetMatching")
            copyServices = Self.resolve(handle, "IOHIDEventSystemClientCopyServices")
            copyServiceProperty = Self.resolve(handle, "IOHIDServiceClientCopyProperty")
            setServiceProperty = Self.resolve(handle, "IOHIDServiceClientSetProperty")
        }

        private static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
    }

    private static let linearPrefKey = "com.apple.mouse.linear" as CFString
    private static let hidMouseAccelKey = "HIDMouseAcceleration" as CFString
    private static let hidUseLinearKey = "HIDUseLinearScalingMouseAcceleration" as CFString

    private static func captureSystemSnapshot() -> PointerSettingsSnapshot {
        let accel = readSystemMouseAcceleration()
        let rawLinear = CFPreferencesCopyValue(
            linearPrefKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let existed = rawLinear != nil
        let linearBool = (rawLinear as? Bool) ?? false
        return PointerSettingsSnapshot(
            mouseAcceleration: accel,
            linearPreferenceExisted: existed,
            linearPreferenceValue: linearBool
        )
    }

    private static func readSystemMouseAcceleration() -> Double? {
        let syms = IOKitSymbols.shared
        guard let openFn = syms.openEventStatus,
              let closeFn = syms.closeEventStatus,
              let getFn = syms.getAccelerationWithKey
        else {
            return nil
        }

        let handle = openFn()
        guard handle != 0 else { return nil }
        defer { closeFn(handle) }

        var current: Double = 0
        let result = getFn(handle, hidMouseAccelKey, &current)
        return result == KERN_SUCCESS ? current : nil
    }

    private static func setSystemMouseAcceleration(_ value: Double) -> Bool {
        let syms = IOKitSymbols.shared
        guard let openFn = syms.openEventStatus,
              let closeFn = syms.closeEventStatus,
              let setFn = syms.setAccelerationWithKey
        else {
            return false
        }

        let handle = openFn()
        guard handle != 0 else { return false }
        defer { closeFn(handle) }

        return setFn(handle, hidMouseAccelKey, value) == KERN_SUCCESS
    }

    private static func applyViaHIDEventSystemClient(
        accelerationValue: Double,
        useLinearScaling: Bool
    ) -> Int {
        let syms = IOKitSymbols.shared
        guard let createClient = syms.createClient,
              let setMatching = syms.setMatching,
              let copyServices = syms.copyServices,
              let setProperty = syms.setServiceProperty
        else {
            return 0
        }

        guard let client = createClient(kCFAllocatorDefault) else {
            return 0
        }
        defer { Unmanaged<AnyObject>.fromOpaque(client).release() }

        let matching: [String: Any] = [
            "DeviceUsagePage": 1, // Generic Desktop
            "DeviceUsage": 2      // Mouse
        ]
        setMatching(client, matching as CFDictionary)

        guard let rawServices = copyServices(client) else {
            return 0
        }
        let services = Unmanaged<CFArray>.fromOpaque(rawServices).takeRetainedValue()
        let count = CFArrayGetCount(services)
        guard count > 0 else { return 0 }

        // IOHIDServiceClient expects 16.16 fixed-point integer for HIDMouseAcceleration.
        // Preserve the exact signed value so positive speeds work with linear scaling on macOS 14+
        // and any pre-existing negative acceleration value is restored verbatim.
        let fixedPointAccel = Int(round(accelerationValue * 65536.0))
        let accelNumber = NSNumber(value: fixedPointAccel)
        let linearNumber = NSNumber(value: useLinearScaling ? 1 : 0)
        let accelRef = Unmanaged.passUnretained(accelNumber).toOpaque()
        let linearRef = Unmanaged.passUnretained(linearNumber).toOpaque()

        var updatedCount = 0
        withExtendedLifetime((accelNumber, linearNumber)) {
            for index in 0..<count {
                guard let rawService = CFArrayGetValueAtIndex(services, index) else { continue }
                if isBuiltInOrTrackpadService(rawService, copyProperty: syms.copyServiceProperty) {
                    continue
                }
                let linearOk = setProperty(rawService, hidUseLinearKey, linearRef).boolValue
                let speedOk = setProperty(rawService, hidMouseAccelKey, accelRef).boolValue
                if linearOk || speedOk {
                    updatedCount += 1
                }
            }
        }
        return updatedCount
    }

    private static func isBuiltInOrTrackpadService(
        _ service: UnsafeRawPointer,
        copyProperty: IOKitSymbols.CopyPropertyFn?
    ) -> Bool {
        guard let copyProperty else { return false }

        if let rawBuiltIn = copyProperty(service, "Built-In" as CFString) {
            let value = Unmanaged<AnyObject>.fromOpaque(rawBuiltIn).takeRetainedValue()
            if (value as? NSNumber)?.boolValue == true {
                return true
            }
        }

        if let rawProduct = copyProperty(service, "Product" as CFString) {
            let value = Unmanaged<AnyObject>.fromOpaque(rawProduct).takeRetainedValue()
            if let product = value as? String, product.lowercased().contains("trackpad") {
                return true
            }
        }

        return false
    }

    private static func writeLinearPreference(_ enabled: Bool) -> Bool {
        CFPreferencesSetValue(
            linearPrefKey,
            enabled ? kCFBooleanTrue : kCFBooleanFalse,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    private static func removeLinearPreference() -> Bool {
        CFPreferencesSetValue(
            linearPrefKey,
            nil,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }
}
