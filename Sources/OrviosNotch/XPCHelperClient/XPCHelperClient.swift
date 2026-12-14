import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation
import IOKit

/// In-process implementation of the former BoringNotchXPCHelper.
/// Because orvios is a non-sandboxed app with its own Accessibility permission,
/// running accessibility, keyboard backlight, and built-in display brightness
/// queries directly in-process avoids requiring a second XPC bundle or separate TCC grant.
final class XPCHelperClient: NSObject {
    nonisolated static let shared = XPCHelperClient()

    private var lastKnownAuthorization: Bool?
    private var monitoringTask: Task<Void, Never>?
    private var monitorObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private let monitorLock = NSLock()

    private final class KeyboardBrightnessClient: @unchecked Sendable {
        private static let keyboardID: UInt64 = 1
        private var clientInstance: NSObject?
        private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
        private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

        init() {
            var loaded = false
            let bundlePaths = [
                "/System/Library/PrivateFrameworks/CoreBrightness.framework",
                "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
            ]
            for path in bundlePaths where !loaded {
                if let bundle = Bundle(path: path) {
                    loaded = bundle.load()
                }
            }
            if loaded, let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
                clientInstance = cls.init()
            }
        }

        var isAvailable: Bool { clientInstance != nil }

        func currentBrightness() -> Float? {
            guard let clientInstance,
                  let fn: BrightnessGetter = methodIMP(on: clientInstance, selector: getSelector, as: BrightnessGetter.self)
            else { return nil }
            return fn(clientInstance, getSelector, Self.keyboardID)
        }

        func setBrightness(_ value: Float) -> Bool {
            guard let clientInstance,
                  let fn: BrightnessSetter = methodIMP(on: clientInstance, selector: setSelector, as: BrightnessSetter.self)
            else { return false }
            return fn(clientInstance, setSelector, value, Self.keyboardID).boolValue
        }

        private typealias BrightnessGetter = @convention(c) (NSObject, Selector, UInt64) -> Float
        private typealias BrightnessSetter = @convention(c) (NSObject, Selector, Float, UInt64) -> ObjCBool

        private func methodIMP<T>(on object: NSObject, selector: Selector, as type: T.Type) -> T? {
            guard let cls = object_getClass(object),
                  let method = class_getInstanceMethod(cls, selector)
            else { return nil }
            let imp = method_getImplementation(method)
            return unsafeBitCast(imp, to: type)
        }
    }

    private enum DisplayServicesHandle {
        nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? = {
            let paths = [
                "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                "/System/Library/PrivateFrameworks/DisplayServices.framework/Versions/Current/DisplayServices"
            ]
            for p in paths {
                if let h = dlopen(p, RTLD_LAZY) { return h }
            }
            return nil
        }()
    }

    private static let keyboardClient = KeyboardBrightnessClient()

    deinit {
        stopMonitoringAccessibilityAuthorization()
    }

    @MainActor
    private func notifyAuthorizationChange(_ granted: Bool) {
        guard lastKnownAuthorization != granted else { return }
        lastKnownAuthorization = granted
        NotificationCenter.default.post(
            name: .accessibilityAuthorizationChanged,
            object: nil,
            userInfo: ["granted": granted]
        )
    }

    // MARK: - Monitoring

    nonisolated func startMonitoringAccessibilityAuthorization(every interval: TimeInterval = 3.0) {
        stopMonitoringAccessibilityAuthorization()

        let recheck: @Sendable (Notification) -> Void = { [weak self] _ in
            Task.detached { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                _ = await self?.isAccessibilityAuthorized()
            }
        }
        let distributedCenter: NotificationCenter = DistributedNotificationCenter.default()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let observers: [(center: NotificationCenter, token: NSObjectProtocol)] = [
            (distributedCenter, distributedCenter.addObserver(
                forName: Notification.Name("com.apple.accessibility.api"),
                object: nil, queue: nil, using: recheck)),
            (workspaceCenter, workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil, queue: nil, using: recheck)),
        ]

        let task = Task.detached { [weak self] in
            var delay = max(interval, 0.5)
            let maxDelay = max(delay, 30.0)
            while !Task.isCancelled {
                guard let self else { return }
                let authorized = await self.isAccessibilityAuthorized()
                if authorized { return }
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch { return }
                delay = min(delay * 2, maxDelay)
            }
        }

        monitorLock.lock()
        monitorObservers = observers
        monitoringTask = task
        monitorLock.unlock()
    }

    nonisolated func stopMonitoringAccessibilityAuthorization() {
        monitorLock.lock()
        let task = monitoringTask
        let observers = monitorObservers
        monitoringTask = nil
        monitorObservers = []
        monitorLock.unlock()

        task?.cancel()
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
    }

    var isMonitoring: Bool {
        monitorLock.lock()
        defer { monitorLock.unlock() }
        return monitoringTask != nil || !monitorObservers.isEmpty
    }

    // MARK: - Accessibility

    nonisolated func requestAccessibilityAuthorization() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    nonisolated func isAccessibilityAuthorized() async -> Bool {
        let result = AXIsProcessTrusted()
        await MainActor.run {
            notifyAuthorizationChange(result)
        }
        return result
    }

    nonisolated func ensureAccessibilityAuthorization(promptIfNeeded: Bool) async -> Bool {
        if AXIsProcessTrusted() {
            await MainActor.run { notifyAuthorizationChange(true) }
            return true
        }

        if promptIfNeeded {
            requestAccessibilityAuthorization()
            try? await Task.sleep(for: .milliseconds(500))
        }

        let result = AXIsProcessTrusted()
        await MainActor.run {
            notifyAuthorizationChange(result)
        }
        return result
    }

    // MARK: - Keyboard Brightness

    nonisolated func isKeyboardBrightnessAvailable() async -> Bool {
        Self.keyboardClient.isAvailable
    }

    nonisolated func currentKeyboardBrightness() async -> Float? {
        Self.keyboardClient.currentBrightness()
    }

    nonisolated func setKeyboardBrightness(_ value: Float) async -> Bool {
        Self.keyboardClient.setBrightness(value)
    }

    // MARK: - Screen Brightness

    nonisolated func isScreenBrightnessAvailable() async -> Bool {
        let displayID = CGMainDisplayID()
        var b: Float = 0
        if displayServicesGetBrightness(displayID: displayID, out: &b) {
            return true
        }
        if let io = ioServiceFor(displayID: displayID) {
            defer { IOObjectRelease(io) }
            return true
        }
        return false
    }

    nonisolated func currentScreenBrightness() async -> Float? {
        var b: Float = 0
        if displayServicesGetBrightness(displayID: CGMainDisplayID(), out: &b) {
            return b
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            defer { IOObjectRelease(io) }
            var level: Float = 0
            if IODisplayGetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, &level) == kIOReturnSuccess {
                return level
            }
        }
        return nil
    }

    nonisolated func setScreenBrightness(_ value: Float) async -> Bool {
        let clamped = max(0, min(1, value))
        if displayServicesSetBrightness(displayID: CGMainDisplayID(), value: clamped) {
            return true
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            defer { IOObjectRelease(io) }
            return IODisplaySetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, clamped) == kIOReturnSuccess
        }
        return false
    }

    // MARK: - DisplayServices / IOKit Helpers

    private nonisolated func displayServicesGetBrightness(displayID: CGDirectDisplayID, out: inout Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesGetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        var tmp: Float = 0
        let r = fn(displayID, &tmp)
        if r == 0 { out = tmp; return true }
        return false
    }

    private nonisolated func displayServicesSetBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesSetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(displayID, value) == 0
    }

    private nonisolated func ioServiceFor(displayID: CGDirectDisplayID) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            let info = IODisplayCreateInfoDictionary(service, 0).takeRetainedValue() as NSDictionary
            if let vendorID = info[kDisplayVendorID] as? UInt32,
               let productID = info[kDisplayProductID] as? UInt32,
               vendorID == CGDisplayVendorNumber(displayID),
               productID == CGDisplayModelNumber(displayID) {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }
}

extension Notification.Name {
    static let accessibilityAuthorizationChanged = Notification.Name("accessibilityAuthorizationChanged")
}
