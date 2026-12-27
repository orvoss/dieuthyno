import AppKit
import Carbon
import Foundation
import DieuthynoCore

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

    /// Stable `ShortcutRegistry` binding ID and human-readable labels for conflict reporting.
    public nonisolated let bindingID: String
    public nonisolated let ownerName: String
    public nonisolated let actionName: String

    /// - Parameters:
    ///   - ownerName: Utility name shown in conflict messages. Derived from the calling file when `nil`
    ///     (e.g. `ForceClickUtility.swift` → "Force Click").
    ///   - actionName: Action name shown in conflict messages. Derived from the calling property when `nil`
    ///     (e.g. `ocrHotkeyManager` → "OCR"; plain `hotkeyManager` → "Toggle Shortcut").
    ///   - bindingID: Explicit registry ID. Defaults to one derived from the call site, which is stable across launches.
    public init(
        ownerName: String? = nil,
        actionName: String? = nil,
        bindingID: String? = nil,
        file: String = #fileID,
        property: String = #function
    ) {
        self.hotKeyID = Self.nextHotKeyID
        Self.nextHotKeyID &+= 1
        self.ownerName = ownerName ?? Self.derivedOwnerName(fromFile: file)
        // In a stored-property initializer `#function` is the enclosing type name, not the property name.
        self.actionName = actionName
            ?? (property == Self.fileStem(of: file) ? "Toggle Shortcut" : Self.derivedActionName(fromProperty: property))
        self.bindingID = bindingID ?? "hotkey.\(Self.fileStem(of: file)).\(property)"
        Self.ensureSharedEventHandlerInstalled()
        Self.registeredManagers[hotKeyID] = WeakBox(self)
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        let id = hotKeyID
        let bindingID = bindingID
        Task { @MainActor in
            GlobalHotkeyManager.registeredManagers.removeValue(forKey: id)
            // Only drop the binding if no live manager has taken over the same ID.
            let stillOwned = GlobalHotkeyManager.registeredManagers.values.contains {
                $0.value?.bindingID == bindingID
            }
            if !stillOwned {
                ShortcutRegistry.shared.removeBinding(id: bindingID)
            }
        }
    }

    // MARK: - Registry metadata

    private nonisolated static func fileStem(of fileID: String) -> String {
        let name = fileID.split(separator: "/").last.map(String.init) ?? fileID
        return name.hasSuffix(".swift") ? String(name.dropLast(".swift".count)) : name
    }

    private nonisolated static func derivedOwnerName(fromFile fileID: String) -> String {
        var stem = fileStem(of: fileID)
        if stem.hasSuffix("Utility") { stem = String(stem.dropLast("Utility".count)) }
        guard !stem.isEmpty else { return "Utility" }
        let spaced = humanized(stem)
        return spaced == "Air Drop" ? "AirDrop" : spaced
    }

    private nonisolated static func derivedActionName(fromProperty property: String) -> String {
        var base = property
        for suffix in ["HotkeyManager", "HotKeyManager", "Manager"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        // Not a plain identifier (e.g. `init()` when created from an initializer body).
        guard base.allSatisfy({ $0.isLetter || $0.isNumber }) else { return "Shortcut" }
        if base.isEmpty || base.lowercased() == "hotkey" || base.lowercased() == "toggle" {
            return "Toggle Shortcut"
        }
        let words = humanized(base)
        return words.count <= 3 ? words.uppercased() : words
    }

    /// Splits camelCase / PascalCase into capitalised words ("colorPicker" → "Color Picker").
    private nonisolated static func humanized(_ identifier: String) -> String {
        var result = ""
        var previousWasLower = false
        for character in identifier {
            if character.isUppercase, previousWasLower {
                result.append(" ")
            }
            result.append(character)
            previousWasLower = character.isLowercase || character.isNumber
        }
        guard let first = result.first else { return result }
        return first.uppercased() + result.dropFirst()
    }

    private func syncRegistryBinding() {
        ShortcutRegistry.shared.setBinding(
            id: bindingID,
            ownerName: ownerName,
            actionName: actionName,
            shortcut: registeredHotkey
        )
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
            name: .dieuthynoShortcutRecordingSuspensionDidChange,
            object: nil,
            userInfo: [DieuthynoShortcutNotificationKey.isSuspended: isSuspended]
        )
    }

    @discardableResult
    public func register(_ hotkey: GlobalHotkey?) -> Bool {
        // A failed registration leaves a binding behind with no registered hotkey; clearing must drop it.
        if hotkey == registeredHotkey,
           hotkey != nil || ShortcutRegistry.shared.bindings[bindingID] == nil {
            return true
        }

        unregister()

        guard let hotkey, hotkey.isValidGlobalShortcut else {
            return true
        }

        registeredHotkey = hotkey
        // Publish the binding even if Carbon registration fails below, so the colliding
        // owners still show up in conflict warnings.
        syncRegistryBinding()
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
        ShortcutRegistry.shared.removeBinding(id: bindingID)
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
