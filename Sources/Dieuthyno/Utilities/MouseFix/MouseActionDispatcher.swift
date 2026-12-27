import AppKit
import CoreGraphics
import Darwin
import Foundation
import DieuthynoCore

/// Executes high-level `MouseAction`s (Mission Control, App Exposé, Spaces, Navigation,
/// Smart Zoom, Look Up, clicks, and custom shortcuts) with clean fallbacks and synthetic tagging.
public final class MouseActionDispatcher {
    private typealias CoreDockSendNotificationFn = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

    private static let coreDockSendNotification: CoreDockSendNotificationFn? = {
        let paths = [
            "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices",
            "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        ]
        for path in paths {
            guard let handle = dlopen(path, RTLD_LAZY) else { continue }
            if let symbol = dlsym(handle, "CoreDockSendNotification") {
                return unsafeBitCast(symbol, to: CoreDockSendNotificationFn.self)
            }
        }
        return nil
    }()

    public init() {}

    public func perform(_ action: MouseAction, at location: CGPoint, flags: CGEventFlags = []) {
        switch action {
        case .none:
            return

        case .middleClick:
            postOtherMouseClick(buttonNumber: 2, at: location, flags: flags)

        case .primaryClick:
            postPrimaryOrSecondaryClick(isRight: false, at: location, flags: flags)

        case .secondaryClick:
            postPrimaryOrSecondaryClick(isRight: true, at: location, flags: flags)

        case .navigateBack:
            // Universal macOS Back shortcut (⌘[) — works in Safari, Chrome, Arc, Firefox, Finder, Xcode.
            postKeyCombo(keyCode: 33, flags: .maskCommand)

        case .navigateForward:
            // Universal macOS Forward shortcut (⌘]).
            postKeyCombo(keyCode: 30, flags: .maskCommand)

        case .missionControl:
            if !sendCoreDock("com.apple.expose.awake") {
                postSymbolicHotkeyOrFallback(id: "32", fallbackKeyCode: 126, fallbackFlags: .maskControl)
            }

        case .appExpose:
            if !sendCoreDock("com.apple.expose.front.awake") {
                postSymbolicHotkeyOrFallback(id: "33", fallbackKeyCode: 125, fallbackFlags: .maskControl)
            }

        case .showDesktop:
            if !sendCoreDock("com.apple.showdesktop.awake") {
                postSymbolicHotkeyOrFallback(id: "36", fallbackKeyCode: 103, fallbackFlags: [])
            }

        case .launchpad:
            if !sendCoreDock("com.apple.launchpad.toggle") {
                let launchpadURL = URL(fileURLWithPath: "/System/Applications/Launchpad.app")
                NSWorkspace.shared.open(launchpadURL)
            }

        case .spaceLeft:
            postSymbolicHotkeyOrFallback(id: "79", fallbackKeyCode: 123, fallbackFlags: .maskControl)

        case .spaceRight:
            postSymbolicHotkeyOrFallback(id: "81", fallbackKeyCode: 124, fallbackFlags: .maskControl)

        case .smartZoom:
            postSmartZoom(at: location)

        case .lookUp:
            // Native macOS Look Up & Data Detectors shortcut (⌃⌘D).
            postKeyCombo(keyCode: 2, flags: [.maskControl, .maskCommand])

        case .keyboardShortcut(let shortcut):
            postKeyCombo(
                keyCode: CGKeyCode(truncatingIfNeeded: shortcut.keyCode),
                flags: Self.cgEventFlags(from: shortcut.modifiers)
            )
        }
    }

    /// Replays a native press + release for an extra mouse button (e.g. Middle Click when not dragged).
    ///
    /// If the pointer has already moved away from `location` (for example during a double-click wait),
    /// immediately restores the pointer to its current location so replaying the click at the original
    /// target never pulls the cursor back.
    public func replayOtherMouseClick(button: MouseButton, at location: CGPoint, flags: CGEventFlags) {
        let currentLocation = CGEvent(source: nil)?.location
        postOtherMouseClick(
            buttonNumber: Int64(button.rawValue),
            at: location,
            flags: flags,
            restoreCursorTo: currentLocation
        )
    }

    /// Emits zoom in/out steps (triggered by Modifier + Scroll).
    public func postZoom(steps: Int) {
        guard steps != 0 else { return }
        // ⌘= (keyCode 24) zooms in; ⌘- (keyCode 27) zooms out across browsers, Preview, editors.
        let keyCode: CGKeyCode = steps > 0 ? 24 : 27
        let count = min(abs(steps), 4)
        for _ in 0..<count {
            postKeyCombo(keyCode: keyCode, flags: .maskCommand)
        }
    }

    // MARK: - Private Synthesis Helpers

    @discardableResult
    private func sendCoreDock(_ notification: String) -> Bool {
        guard let fn = Self.coreDockSendNotification else {
            return false
        }
        fn(notification as CFString, nil)
        return true
    }

    private func postPrimaryOrSecondaryClick(isRight: Bool, at location: CGPoint, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = isRight ? .right : .left

        guard let down = CGEvent(
                mouseEventSource: source,
                mouseType: downType,
                mouseCursorPosition: location,
                mouseButton: button
              ),
              let up = CGEvent(
                mouseEventSource: source,
                mouseType: upType,
                mouseCursorPosition: location,
                mouseButton: button
              )
        else {
            return
        }

        let preserved = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        down.flags = preserved
        up.flags = preserved
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        up.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    private func postOtherMouseClick(
        buttonNumber: Int64,
        at location: CGPoint,
        flags: CGEventFlags,
        restoreCursorTo: CGPoint? = nil
    ) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(
                mouseEventSource: source,
                mouseType: .otherMouseDown,
                mouseCursorPosition: location,
                mouseButton: .center
              ),
              let up = CGEvent(
                mouseEventSource: source,
                mouseType: .otherMouseUp,
                mouseCursorPosition: location,
                mouseButton: .center
              )
        else {
            return
        }

        let preserved = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        down.flags = preserved
        up.flags = preserved
        down.setIntegerValueField(.mouseEventButtonNumber, value: buttonNumber)
        up.setIntegerValueField(.mouseEventButtonNumber, value: buttonNumber)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        up.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)

        if let restoreCursorTo,
           hypot(restoreCursorTo.x - location.x, restoreCursorTo.y - location.y) > 0.5,
           let move = CGEvent(
               mouseEventSource: source,
               mouseType: .mouseMoved,
               mouseCursorPosition: restoreCursorTo,
               mouseButton: .left
           ) {
            move.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
            move.post(tap: .cgSessionEventTap)
        }
    }

    private func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return
        }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
    }

    /// Reads the user's configured macOS Symbolic Hotkey (e.g. `"79"` = Move left a space,
    /// `"81"` = Move right a space) and posts it, falling back to standard macOS defaults.
    private func postSymbolicHotkeyOrFallback(
        id: String,
        fallbackKeyCode: CGKeyCode,
        fallbackFlags: CGEventFlags
    ) {
        // A disabled shortcut is not consumed by macOS; posting it would type into the frontmost app.
        let hotkeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        guard !Self.isSymbolicHotkeyDisabled(id: id, in: hotkeys) else { return }

        if let resolved = Self.readSymbolicHotkey(id: id) {
            postKeyCombo(keyCode: resolved.keyCode, flags: resolved.flags)
        } else {
            postKeyCombo(keyCode: fallbackKeyCode, flags: fallbackFlags)
        }
    }

    /// Synthesizes a native macOS Smart Zoom (`NSEvent.EventType.smartMagnify` = 32) gesture event.
    private func postSmartZoom(at location: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(source: source) else { return }

        // kCGEventGesture (29) carrying kIOHIDEventTypeZoomToggle (32) in gesture subtype field (110).
        if let gestureType = CGEventType(rawValue: 29) {
            event.type = gestureType
        }
        event.location = location
        if let subtypeField = CGEventField(rawValue: 110) {
            event.setIntegerValueField(subtypeField, value: 32)
        }
        event.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        event.post(tap: .cgSessionEventTap)
    }

    static func isSymbolicHotkeyDisabled(id: String, in hotkeys: [String: Any]?) -> Bool {
        let entry = hotkeys?[id] as? [String: Any]
        return (entry?["enabled"] as? Bool) == false
    }

    private static func readSymbolicHotkey(id: String) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        guard let suite = UserDefaults(suiteName: "com.apple.symbolichotkeys"),
              let hotkeys = suite.dictionary(forKey: "AppleSymbolicHotKeys"),
              let entry = hotkeys[id] as? [String: Any],
              (entry["enabled"] as? Bool) ?? true,
              let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Int],
              params.count >= 3
        else {
            return nil
        }

        let keyCode = params[1]
        let rawModifiers = UInt64(bitPattern: Int64(params[2]))
        guard keyCode >= 0, keyCode <= Int(UInt16.max) else {
            return nil
        }

        let mask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        let flags = CGEventFlags(rawValue: rawModifiers).intersection(mask)
        return (CGKeyCode(keyCode), flags)
    }

    private static func cgEventFlags(from modifiers: GlobalHotkey.Modifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option)  { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift)   { flags.insert(.maskShift) }
        return flags
    }
}
