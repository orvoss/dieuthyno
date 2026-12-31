import AppKit
import Carbon
import Foundation
import DieuthynoCore

/// Registers all configured Window Snap keyboard shortcuts with a single Carbon event handler.
@MainActor
public final class WindowSnapHotkeyRouter {
    private nonisolated static let signature: OSType = 0x4F525657 // "ORVW"
    private nonisolated static let registryPrefix = "window-snap."

    public var onActionTriggered: ((WindowSnapAction) -> Void)?
    public private(set) var failedActions: Set<WindowSnapAction> = []

    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: WindowSnapAction] = [:]
    private var nextID: UInt32 = 1
    private var activeShortcuts: [WindowSnapAction: GlobalHotkey] = [:]
    private var isSuspended: Bool = false
    private nonisolated(unsafe) var suspensionObserver: NSObjectProtocol?

    /// `ShortcutRegistry` binding ID for an action's shortcut.
    public nonisolated static func bindingID(for action: WindowSnapAction) -> String {
        registryPrefix + action.rawValue
    }

    public init() {
        installEventHandler()
        isSuspended = GlobalHotkeyManager.isRecordingSuspended
        suspensionObserver = NotificationCenter.default.addObserver(
            forName: .dieuthynoShortcutRecordingSuspensionDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let suspended = notification.userInfo?[DieuthynoShortcutNotificationKey.isSuspended] as? Bool ?? false
            MainActor.assumeIsolated {
                self?.setSuspended(suspended)
            }
        }
    }

    deinit {
        if let suspensionObserver {
            NotificationCenter.default.removeObserver(suspensionObserver)
        }
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        let prefix = Self.registryPrefix
        Task { @MainActor in
            ShortcutRegistry.shared.removeBindings(withPrefix: prefix)
        }
    }

    public func register(shortcuts: [WindowSnapAction: GlobalHotkey]) {
        activeShortcuts = shortcuts
        syncRegistryBindings()
        unregisterCarbonHotKeys()
        guard !isSuspended else { return }
        registerCarbonHotKeys()
    }

    public func unregisterAll() {
        activeShortcuts.removeAll()
        syncRegistryBindings()
        unregisterCarbonHotKeys()
    }

    /// Mirrors `activeShortcuts` into `ShortcutRegistry`, dropping stale `window-snap.` bindings first.
    private func syncRegistryBindings() {
        let registry = ShortcutRegistry.shared
        registry.removeBindings(withPrefix: Self.registryPrefix)
        for action in WindowSnapAction.allCases {
            guard let hotkey = activeShortcuts[action], hotkey.isValidGlobalShortcut else { continue }
            registry.setBinding(
                id: Self.bindingID(for: action),
                ownerName: "Window Snap",
                actionName: action.displayName,
                shortcut: hotkey
            )
        }
    }

    private func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        unregisterCarbonHotKeys()
        if !suspended {
            registerCarbonHotKeys()
        }
    }

    private func registerCarbonHotKeys() {
        var failed: Set<WindowSnapAction> = []

        for action in WindowSnapAction.allCases {
            guard let hotkey = activeShortcuts[action], hotkey.isValidGlobalShortcut else {
                continue
            }

            let hotKeyID = nextID
            nextID &+= 1
            if nextID == 0 { nextID = 1 }

            var ref: EventHotKeyRef?
            let carbonID = EventHotKeyID(signature: Self.signature, id: hotKeyID)
            let status = RegisterEventHotKey(
                hotkey.keyCode,
                Self.carbonModifiers(from: hotkey.modifiers),
                carbonID,
                GetApplicationEventTarget(),
                0,
                &ref
            )

            if status == noErr, let ref {
                registeredRefs[hotKeyID] = ref
                idToAction[hotKeyID] = action
            } else {
                failed.insert(action)
            }
        }

        failedActions = failed
    }

    private func unregisterCarbonHotKeys() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
        failedActions.removeAll()
    }

    private func handleHotKeyID(_ id: UInt32) {
        guard let action = idToAction[id] else { return }
        onActionTriggered?(action)
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonCallback,
            1,
            &eventType,
            userData,
            &handler
        )
        if status == noErr {
            eventHandlerRef = handler
        }
    }

    private nonisolated static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let eventRef, let userData else {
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
        guard status == noErr, hotKeyID.signature == WindowSnapHotkeyRouter.signature else {
            return OSStatus(eventNotHandledErr)
        }

        let router = Unmanaged<WindowSnapHotkeyRouter>.fromOpaque(userData).takeUnretainedValue()
        let matchedID = hotKeyID.id
        Task { @MainActor in
            router.handleHotKeyID(matchedID)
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
