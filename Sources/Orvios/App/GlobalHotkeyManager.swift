import AppKit
import Carbon
import Foundation
import OrviosCore

/// Registers a single Carbon global hotkey for toggling a utility from anywhere in macOS.
/// Does not require Accessibility permission and adds zero overhead to pointer events.
@MainActor
public final class GlobalHotkeyManager {
    private nonisolated static let signature: OSType = 0x4F525648 // "ORVH"
    private static var nextHotKeyID: UInt32 = 1

    private final class WeakBox {
        weak var value: GlobalHotkeyManager?
        init(_ value: GlobalHotkeyManager) { self.value = value }
    }

    private static var sharedEventHandlerRef: EventHandlerRef?
    private static var registeredManagers: [UInt32: WeakBox] = [:]
    private static var suspensionCount: Int = 0

    public var onHotKeyPressed: (() -> Void)?

    private nonisolated let hotKeyID: UInt32
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private var registeredHotkey: GlobalHotkey?

    public init() {
        self.hotKeyID = Self.nextHotKeyID
        Self.nextHotKeyID &+= 1
        Self.ensureSharedEventHandlerInstalled()
        Self.registeredManagers[hotKeyID] = WeakBox(self)
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        let id = hotKeyID
        Task { @MainActor in
            GlobalHotkeyManager.registeredManagers.removeValue(forKey: id)
        }
    }

    /// Temporarily suspends all registered Carbon hotkeys while the user records a new shortcut
    /// so existing shortcuts do not intercept keystrokes meant for `HotkeyRecorderControl`.
    public static var isRecordingSuspended: Bool { suspensionCount > 0 }

    public static func beginRecordingSuspension() {
        suspensionCount += 1
        guard suspensionCount == 1 else { return }
        pruneDeadManagers()
        for box in registeredManagers.values {
            box.value?.unregisterCarbonHandleOnly()
        }
        postSuspensionChange(isSuspended: true)
    }

    public static func endRecordingSuspension() {
        guard suspensionCount > 0 else { return }
        suspensionCount -= 1
        guard suspensionCount == 0 else { return }
        pruneDeadManagers()
        for box in registeredManagers.values {
            box.value?.reregisterStoredHotkeyIfNeeded()
        }
        postSuspensionChange(isSuspended: false)
    }

    private static func postSuspensionChange(isSuspended: Bool) {
        NotificationCenter.default.post(
            name: .orviosShortcutRecordingSuspensionDidChange,
            object: nil,
            userInfo: [OrviosShortcutNotificationKey.isSuspended: isSuspended]
        )
    }

    @discardableResult
    public func register(_ hotkey: GlobalHotkey?) -> Bool {
        if hotkey == registeredHotkey {
            return true
        }

        unregister()

        guard let hotkey, hotkey.isValidGlobalShortcut else {
            return true
        }

        registeredHotkey = hotkey
        guard Self.suspensionCount == 0 else {
            return true
        }

        guard registerCarbonHandle(for: hotkey) else {
            registeredHotkey = nil
            return false
        }
        return true
    }

    public func unregister() {
        unregisterCarbonHandleOnly()
        registeredHotkey = nil
    }

    private func registerCarbonHandle(for hotkey: GlobalHotkey) -> Bool {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: hotKeyID)
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            Self.carbonModifiers(from: hotkey.modifiers),
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let ref else {
            return false
        }

        hotKeyRef = ref
        return true
    }

    private func unregisterCarbonHandleOnly() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func reregisterStoredHotkeyIfNeeded() {
        guard hotKeyRef == nil, let hotkey = registeredHotkey else { return }
        _ = registerCarbonHandle(for: hotkey)
    }

    private static func pruneDeadManagers() {
        registeredManagers = registeredManagers.filter { $0.value.value != nil }
    }

    private static func ensureSharedEventHandlerInstalled() {
        guard sharedEventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handler: EventHandlerRef?

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonCallback,
            1,
            &eventType,
            nil,
            &handler
        )

        if status == noErr {
            sharedEventHandlerRef = handler
        }
    }

    private nonisolated static let carbonCallback: EventHandlerUPP = { _, eventRef, _ in
        guard let eventRef else {
            return OSStatus(eventNotHandledErr)
        }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == GlobalHotkeyManager.signature
        else {
            return OSStatus(eventNotHandledErr)
        }

        let matchedID = hotKeyID.id
        Task { @MainActor in
            GlobalHotkeyManager.registeredManagers[matchedID]?.value?.onHotKeyPressed?()
        }
        return noErr
    }

    private static func carbonModifiers(from modifiers: GlobalHotkey.Modifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.option)  { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.shift)   { result |= UInt32(shiftKey) }
        return result
    }
}

public extension GlobalHotkey.Modifiers {
    init(nsEventFlags flags: NSEvent.ModifierFlags) {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option)  { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift)   { result.insert(.shift) }
        self = result
    }
}
