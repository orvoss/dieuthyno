import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import DieuthynoCore

/// Wraps macOS Accessibility (`AXUIElement`) and `NSScreen` coordinate mapping for querying
/// and repositioning application windows across single and multi-display setups.
@MainActor
public final class AccessibilityWindowController {
    private nonisolated(unsafe) static let enhancedUIAttribute: CFString = "AXEnhancedUserInterface" as CFString
    private nonisolated(unsafe) static let fullScreenAttribute: CFString = "AXFullScreen" as CFString
    /// Short per-element AX IPC timeout (120 ms) so a hung target app can never stall a caller
    /// (notably the `CGEventTap` callback) for macOS's default 6-second AX timeout.
    private nonisolated static let axMessagingTimeout: Float = 0.12

    private typealias AXUIElementGetWindowFunc = @convention(c) (
        UnsafeRawPointer,
        UnsafeMutablePointer<CGWindowID>
    ) -> Int32

    private nonisolated static let axUIElementGetWindow: AXUIElementGetWindowFunc? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFunc.self)
    }()

    public init() {}

    /// Height of the primary display in Cocoa points (used for Cocoa <-> Quartz Y-axis conversion).
    public func primaryScreenHeight() -> Double {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return Double(primary.frame.height)
        }
        return Double(NSScreen.main?.frame.height ?? 0)
    }

    /// Returns all active macOS screens in Quartz/AX top-left coordinates.
    public func availableDisplays() -> [DisplaySpace] {
        let primaryHeight = primaryScreenHeight()
        return NSScreen.screens.enumerated().map { index, screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(index + 1)
            let isPrimary = screen.frame.origin == .zero
            let frame = WindowRect.fromCocoaRect(
                x: Double(screen.frame.origin.x),
                y: Double(screen.frame.origin.y),
                width: Double(screen.frame.size.width),
                height: Double(screen.frame.size.height),
                primaryScreenHeight: primaryHeight
            )
            let visible = WindowRect.fromCocoaRect(
                x: Double(screen.visibleFrame.origin.x),
                y: Double(screen.visibleFrame.origin.y),
                width: Double(screen.visibleFrame.size.width),
                height: Double(screen.visibleFrame.size.height),
                primaryScreenHeight: primaryHeight
            )
            return DisplaySpace(
                id: number,
                name: screen.localizedName,
                frame: frame,
                visibleFrame: visible,
                isPrimary: isPrimary
            )
        }
    }

    /// Returns the focused (or main) window of `pid` if accessible.
    public nonisolated func focusedWindow(for pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        applyShortMessagingTimeout(appElement)
        if let focused = copyElementAttribute(kAXFocusedWindowAttribute as CFString, from: appElement) {
            return focused
        }
        if let main = copyElementAttribute(kAXMainWindowAttribute as CFString, from: appElement) {
            return main
        }
        return nil
    }

    /// Locates the window containing a Quartz/AX top-left screen point.
    public nonisolated func windowUnderCursor(at quartzPoint: CGPoint) -> (window: AXUIElement, pid: pid_t, bundleID: String?)? {
        let systemWide = AXUIElementCreateSystemWide()
        applyShortMessagingTimeout(systemWide)
        var hitElement: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(quartzPoint.x),
            Float(quartzPoint.y),
            &hitElement
        )
        guard status == .success, let element = hitElement else {
            return nil
        }
        applyShortMessagingTimeout(element)

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != 0 else { return nil }

        let window = resolveWindowElement(from: element) ?? focusedWindow(for: pid)
        guard let window else { return nil }
        applyShortMessagingTimeout(window)

        let app = NSRunningApplication(processIdentifier: pid)
        return (window: window, pid: pid, bundleID: app?.bundleIdentifier)
    }

    /// WindowServer ID and bounds of the frontmost normal window at a Quartz point. Unlike the AX
    /// calls it does not wait on the target app.
    public nonisolated func windowBounds(at quartzPoint: CGPoint) -> (id: CGWindowID, frame: WindowRect)? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in infoList {
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  bounds.contains(quartzPoint)
            else {
                continue
            }
            let frame = WindowRect(
                x: Double(bounds.origin.x),
                y: Double(bounds.origin.y),
                width: Double(bounds.size.width),
                height: Double(bounds.size.height)
            )
            return (id: id, frame: frame)
        }
        return nil
    }

    /// Returns `true` when `window` is currently in native macOS full-screen mode.
    public nonisolated func isFullScreen(_ window: AXUIElement) -> Bool {
        applyShortMessagingTimeout(window)
        return copyBoolAttribute(Self.fullScreenAttribute, from: window) == true
    }

    /// Reads the current Quartz/AX frame of a window.
    public nonisolated func frame(of window: AXUIElement) -> WindowRect? {
        applyShortMessagingTimeout(window)
        guard let origin = copyPointAttribute(kAXPositionAttribute as CFString, from: window),
              let size = copySizeAttribute(kAXSizeAttribute as CFString, from: window)
        else {
            return nil
        }
        return WindowRect(
            x: Double(origin.x),
            y: Double(origin.y),
            width: Double(size.width),
            height: Double(size.height)
        )
    }

    /// Temporarily disables `AXEnhancedUserInterface` on the application owning `window`.
    /// Returns the application `AXUIElement` if it was previously enabled and should be restored.
    public nonisolated func disableEnhancedUIIfNeeded(for window: AXUIElement) -> AXUIElement? {
        applyShortMessagingTimeout(window)
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        guard pid != 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        applyShortMessagingTimeout(app)
        if copyBoolAttribute(Self.enhancedUIAttribute, from: app) == true {
            AXUIElementSetAttributeValue(app, Self.enhancedUIAttribute, kCFBooleanFalse)
            return app
        }
        return nil
    }

    /// Restores `AXEnhancedUserInterface` on `appElement` previously returned by `disableEnhancedUIIfNeeded(for:)`.
    public nonisolated func restoreEnhancedUI(on appElement: AXUIElement) {
        applyShortMessagingTimeout(appElement)
        AXUIElementSetAttributeValue(appElement, Self.enhancedUIAttribute, kCFBooleanTrue)
    }

    /// Applies `rect` to `window`, optionally disabling `AXEnhancedUserInterface` so Chromium/Electron
    /// windows resize reliably without animation fighting.
    @discardableResult
    public nonisolated func setFrame(_ rect: WindowRect, on window: AXUIElement, manageEnhancedUI: Bool = true) -> Bool {
        applyShortMessagingTimeout(window)
        let appToRestore: AXUIElement? = manageEnhancedUI ? disableEnhancedUIIfNeeded(for: window) : nil
        defer {
            if let appToRestore {
                restoreEnhancedUI(on: appToRestore)
            }
        }

        // Setting size -> position -> size handles cross-display jumps and min/max size constraints cleanly.
        let targetSize = CGSize(width: rect.width, height: rect.height)
        let targetOrigin = CGPoint(x: rect.x, y: rect.y)

        _ = setSizeAttribute(targetSize, on: window)
        let posOK = setPointAttribute(targetOrigin, on: window)
        let sizeOK = setSizeAttribute(targetSize, on: window)
        return posOK || sizeOK
    }

    /// Sets only the origin of a window (faster during live modifier dragging).
    @discardableResult
    public nonisolated func setOrigin(_ origin: WindowPoint, on window: AXUIElement) -> Bool {
        applyShortMessagingTimeout(window)
        return setPointAttribute(CGPoint(x: origin.x, y: origin.y), on: window)
    }

    /// Stable identifier for restore-frame tracking.
    public nonisolated func windowKey(for window: AXUIElement, pid: pid_t) -> String {
        applyShortMessagingTimeout(window)
        if let wid = Self.windowID(for: window) {
            return "wid:\(wid)"
        }
        let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, from: window) ?? ""
        return "\(pid):\(subrole):\(CFHash(window))"
    }

    // MARK: - Private AX Helpers

    /// Applies the short AX messaging timeout (120 ms) to `element` (app, window or child element).
    nonisolated func applyShortMessagingTimeout(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, Self.axMessagingTimeout)
    }

    nonisolated static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn = axUIElementGetWindow else { return nil }
        var wid: CGWindowID = 0
        let status: Int32 = withExtendedLifetime(element) {
            let ptr = UnsafeRawPointer(Unmanaged.passUnretained(element).toOpaque())
            return fn(ptr, &wid)
        }
        guard status == AXError.success.rawValue, wid != 0 else {
            return nil
        }
        return wid
    }

    private nonisolated func resolveWindowElement(from element: AXUIElement) -> AXUIElement? {
        if copyStringAttribute(kAXRoleAttribute as CFString, from: element) == (kAXWindowRole as String) {
            return element
        }
        if let directWindow = copyElementAttribute(kAXWindowAttribute as CFString, from: element) {
            return directWindow
        }

        var current: AXUIElement? = element
        for _ in 0..<12 {
            guard let node = current else { break }
            if copyStringAttribute(kAXRoleAttribute as CFString, from: node) == (kAXWindowRole as String) {
                return node
            }
            current = copyElementAttribute(kAXParentAttribute as CFString, from: node)
        }
        return nil
    }

    private nonisolated func copyElementAttribute(_ attribute: CFString, from element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        let resolved = raw as! AXUIElement
        applyShortMessagingTimeout(resolved)
        return resolved
    }

    private nonisolated func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private nonisolated func copyBoolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? Bool
    }

    private nonisolated func copyPointAttribute(_ attribute: CFString, from element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private nonisolated func copySizeAttribute(_ attribute: CFString, from element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    private nonisolated func setPointAttribute(_ point: CGPoint, on element: AXUIElement) -> Bool {
        var mutablePoint = point
        guard let axValue = AXValueCreate(.cgPoint, &mutablePoint) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axValue) == .success
    }

    private nonisolated func setSizeAttribute(_ size: CGSize, on element: AXUIElement) -> Bool {
        var mutableSize = size
        guard let axValue = AXValueCreate(.cgSize, &mutableSize) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axValue) == .success
    }
}
