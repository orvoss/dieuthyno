import AppKit
import CoreGraphics
import Foundation

/// A parsed macOS media key event (`NX_SYSDEFINED`, subtype 8).
public struct SystemMediaKeyEvent: Equatable, Sendable {
    /// IOKit/hidsystem/ev_keymap.h `NX_KEYTYPE_*` constants.
    public enum KeyType: Int, Equatable, Sendable {
        case soundUp = 0
        case soundDown = 1
        case brightnessUp = 2
        case brightnessDown = 3
        case mute = 7
        case keyboardBrightnessUp = 21
        case keyboardBrightnessDown = 22
    }

    public let keyType: KeyType
    public let option: Bool
    public let shift: Bool
    public let command: Bool
    public let isKeyDown: Bool

    public init(keyType: KeyType, option: Bool, shift: Bool, command: Bool, isKeyDown: Bool) {
        self.keyType = keyType
        self.option = option
        self.shift = shift
        self.command = command
        self.isKeyDown = isKeyDown
    }
}

/// Dispatch priority for media key handlers. Lower raw value is asked first.
public enum MediaKeyPriority: Int, Comparable, Sendable {
    case externalDisplay = 0
    case notchHUD = 10

    public static func < (lhs: MediaKeyPriority, rhs: MediaKeyPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Owns the single `NX_SYSDEFINED` `CGEventTap` shared by every media key consumer, so several
/// features (external display control, notch HUD replacement) don't each install their own tap
/// and fight over the same events.
///
/// Handlers are asked in priority order on key down; the first one returning `true` claims the
/// event. The matching key up is swallowed so macOS never sees an orphaned release.
@MainActor
public final class MediaKeyCoordinator {
    public static let shared = MediaKeyCoordinator()

    private static let sysDefinedRawValue: UInt32 = 14 // NX_SYSDEFINED
    private static let auxControlButtonsSubtype: Int16 = 8

    private struct Registration {
        let id: String
        let priority: MediaKeyPriority
        let prefersHIDTap: Bool
        let order: Int
        let handler: @MainActor (SystemMediaKeyEvent) -> Bool
    }

    private var registrations: [String: Registration] = [:]
    private var nextOrder = 0
    private var observers: [String: @MainActor (Bool) -> Void] = [:]

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// Whether the live tap was requested as an HID tap (even if creation fell back to session).
    private var tapRequestedHID = false
    private var swallowedKeyCodes: Set<Int> = []

    public private(set) var isTapRunning: Bool = false

    private init() {}

    // MARK: - Registration

    /// Registers (or replaces) a handler. Returns `true` if the event tap is running afterwards.
    @discardableResult
    public func registerHandler(
        id: String,
        priority: MediaKeyPriority,
        prefersHIDTap: Bool = false,
        handler: @escaping @MainActor (SystemMediaKeyEvent) -> Bool
    ) -> Bool {
        registrations[id] = Registration(
            id: id,
            priority: priority,
            prefersHIDTap: prefersHIDTap,
            order: nextOrder,
            handler: handler
        )
        nextOrder += 1
        reconcileTap()
        return isTapRunning
    }

    public func unregisterHandler(id: String) {
        guard registrations.removeValue(forKey: id) != nil else { return }
        reconcileTap()
    }

    public func addTapRunningObserver(id: String, observer: @escaping @MainActor (Bool) -> Void) {
        observers[id] = observer
    }

    public func removeTapRunningObserver(id: String) {
        observers.removeValue(forKey: id)
    }

    // MARK: - Tap lifecycle

    private var wantsHIDTap: Bool {
        registrations.values.contains { $0.prefersHIDTap }
    }

    /// Brings the tap in line with the current registrations: tears it down when nobody is
    /// registered, recreates it when the preferred tap location changed, and retries creation
    /// when a previous attempt failed.
    private func reconcileTap() {
        if registrations.isEmpty {
            teardownTap()
            return
        }

        let wantHID = wantsHIDTap
        if eventTap != nil {
            if tapRequestedHID == wantHID { return }
            destroyTap() // mode change: recreate without a running=false flap
        }
        createTap(preferHID: wantHID)
    }

    private func createTap(preferHID: Bool) {
        let mask: CGEventMask = (1 << UInt64(Self.sysDefinedRawValue))
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        func makeTap(_ location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.eventTapCallback,
                userInfo: userInfo
            )
        }

        var tap: CFMachPort?
        if preferHID {
            tap = makeTap(.cghidEventTap) ?? makeTap(.cgSessionEventTap)
        } else {
            tap = makeTap(.cgSessionEventTap)
        }

        guard let tap else {
            setRunning(false)
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            setRunning(false)
            return
        }

        eventTap = tap
        runLoopSource = source
        tapRequestedHID = preferHID
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        setRunning(true)
    }

    /// Releases the Mach port and run loop source without touching `isTapRunning`.
    private func destroyTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        eventTap = nil
        swallowedKeyCodes.removeAll()
    }

    private func teardownTap() {
        destroyTap()
        setRunning(false)
    }

    private func setRunning(_ running: Bool) {
        guard isTapRunning != running else { return }
        isTapRunning = running
        for observer in Array(observers.values) {
            observer(running)
        }
    }

    // MARK: - Event handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            swallowedKeyCodes.removeAll()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    teardownTap()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == DieuthynoSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == Self.sysDefinedRawValue,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype
        else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyState = ((data1 & 0x0000FFFF) & 0xFF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        let isKeyUp = (keyState == 0x0B)

        guard isKeyDown || isKeyUp else {
            return Unmanaged.passUnretained(event)
        }

        if isKeyUp {
            if swallowedKeyCodes.remove(keyCode) != nil {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        guard let keyType = SystemMediaKeyEvent.KeyType(rawValue: keyCode) else {
            return Unmanaged.passUnretained(event)
        }

        let flags = nsEvent.modifierFlags
        let mediaEvent = SystemMediaKeyEvent(
            keyType: keyType,
            option: flags.contains(.option),
            shift: flags.contains(.shift),
            command: flags.contains(.command),
            isKeyDown: true
        )

        let ordered = registrations.values.sorted {
            ($0.priority, $0.order) < ($1.priority, $1.order)
        }
        for registration in ordered where registration.handler(mediaEvent) {
            swallowedKeyCodes.insert(keyCode)
            return nil
        }

        swallowedKeyCodes.remove(keyCode)
        return Unmanaged.passUnretained(event)
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let coordinator = Unmanaged<MediaKeyCoordinator>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            coordinator.handleEvent(type: type, event: event)
        }
    }
}
