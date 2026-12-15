import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation
import IOKit
import DieuthynoCore

/// In-process implementation of the former BoringNotchXPCHelper.
/// Because dieuthyno is a non-sandboxed app with its own Accessibility permission,
/// running accessibility, keyboard backlight, and built-in display brightness
/// queries directly in-process avoids requiring a second XPC bundle or separate TCC grant.
///
/// Accessibility trust is not polled here. The host app's `AccessibilityPermissionManager` owns the
/// single watcher and posts `dieuthyno.accessibilityTrustDidChange` (`userInfo["isTrusted"]`) whenever
/// trust changes; this client also re-checks `AXIsProcessTrusted()` whenever the app becomes active
/// (e.g. returning from System Settings).
final class XPCHelperClient: NSObject, @unchecked Sendable {
    nonisolated static let shared = XPCHelperClient()

    /// Posted by `AccessibilityPermissionManager` in the host app target (which `DieuthynoNotch` cannot import).
    private nonisolated static let trustDidChangeNotification = Notification.Name("dieuthyno.accessibilityTrustDidChange")

    /// Only read and written on the main actor after `init`.
    private var lastKnownAuthorization: Bool
    private var observerTokens: [NSObjectProtocol] = []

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

    override nonisolated init() {
        self.lastKnownAuthorization = AXIsProcessTrusted()
        super.init()
        installObservers()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private nonisolated func installObservers() {
        let center = NotificationCenter.default
        let trustToken = center.addObserver(
            forName: Self.trustDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let trusted = (notification.userInfo?["isTrusted"] as? Bool) ?? AXIsProcessTrusted()
            Task { @MainActor [weak self] in
                self?.notifyAuthorizationChange(trusted)
            }
        }
        let activeToken = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notifyAuthorizationChange(AXIsProcessTrusted())
            }
        }
        observerTokens = [trustToken, activeToken]
    }

    @MainActor
    private func notifyAuthorizationChange(_ granted: Bool) {
        guard lastKnownAuthorization != granted else { return }
        lastKnownAuthorization = granted
        DieuthynoLog.permissions.info("Accessibility authorization changed: \(granted, privacy: .public)")
        NotificationCenter.default.post(
            name: .accessibilityAuthorizationChanged,
            object: nil,
            userInfo: ["granted": granted]
        )
    }

    // MARK: - Monitoring

    /// Kept for source compatibility with `DieuthynoNotch` callers. Trust changes are delivered by the shared
    /// observers installed in `init`, so this only performs a one-off re-check (no timer, no extra observers).
    nonisolated func startMonitoringAccessibilityAuthorization() {
        Task { _ = await isAccessibilityAuthorized() }
    }

    /// No-op: there is no background polling to stop. Retained for source compatibility.
    nonisolated func stopMonitoringAccessibilityAuthorization() {}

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
