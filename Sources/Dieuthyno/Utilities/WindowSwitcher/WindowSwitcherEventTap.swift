import CoreGraphics
import Foundation
import DieuthynoCore

/// Keyboard commands emitted by `WindowSwitcherEventTap` while the switcher HUD is open.
public enum WindowSwitcherKeyCommand: Equatable, Sendable {
    case cycleNext
    case cyclePrevious
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case confirm
    case cancel
    case performAction(WindowSwitcherAction)
}

/// `EventTapHub`-backed keyboard handler intercepting the Window Switcher trigger shortcut (`⌥Tab` by default)
/// and driving keyboard navigation / quick actions / modifier-release confirmation while the HUD is open.
@MainActor
public final class WindowSwitcherEventTap {
    public var configuration: WindowSwitcherConfiguration {
        didSet {
            if !configuration.isEnabled && isSwitcherOpen {
                isSwitcherOpen = false
                confirmOnModifierRelease = false
            }
        }
    }

    public var isSwitcherOpen: Bool = false
    public var confirmOnModifierRelease: Bool = false

    public var onTapRunningChanged: ((Bool) -> Void)?
    public var onTrigger: ((Bool) -> Void)?
    public var onKeyCommand: ((WindowSwitcherKeyCommand) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    /// Stable `EventTapHub` registration identifier (unique per instance).
    private nonisolated let hubID = "windowSwitcher.\(UUID().uuidString)"

    public init(configuration: WindowSwitcherConfiguration) {
        self.configuration = configuration
    }

    deinit {
        // `EventTapHub` is main-actor isolated; hop with a Sendable copy of the id only.
        let id = hubID
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .keyboard, id: id)
        }
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning {
            return true
        }

        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.flagsChanged.rawValue))

        let running = EventTapHub.shared.register(
            channel: .keyboard,
            id: hubID,
            priority: 30,
            eventMask: mask,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(running)
            },
            onTapDisabled: { [weak self] in
                self?.cancelActiveSession()
            },
            handler: { [weak self] type, event in
                self?.handleEvent(type: type, event: event) ?? .passThrough
            }
        )

        guard running else {
            EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
            isRunning = false
            return false
        }

        isRunning = true
        return true
    }

    public func stop() {
        isSwitcherOpen = false
        confirmOnModifierRelease = false
        EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
        isRunning = false
    }

    /// Called by `EventTapHub` when the shared keyboard tap is created, lost, or recovered.
    private func hubTapRunningChanged(_ running: Bool) {
        if running {
            isRunning = true
            return
        }
        guard isRunning else { return }
        isRunning = false
        cancelActiveSession()
    }

    /// Cancels any open switcher session (tap lost or disabled by the system, so the modifier
    /// release that would confirm it may never arrive).
    private func cancelActiveSession() {
        let wasOpen = isSwitcherOpen
        isSwitcherOpen = false
        confirmOnModifierRelease = false
        if wasOpen {
            onKeyCommand?(.cancel)
        }
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> EventTapHub.Disposition {
        guard configuration.isEnabled || isSwitcherOpen else {
            return .passThrough
        }

        let modifiers = Self.modifiers(from: event.flags)

        switch type {
        case .flagsChanged:
            if isSwitcherOpen && confirmOnModifierRelease {
                if WindowSwitcherEngine.areHoldModifiersReleased(
                    currentModifiers: modifiers,
                    trigger: configuration.triggerShortcut
                ) {
                    onKeyCommand?(.confirm)
                }
            }
            // Never swallow modifier transitions so macOS modifier key state remains consistent.
            return .passThrough

        case .keyDown:
            let rawKeyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard rawKeyCode >= 0 else {
                return .passThrough
            }
            let keyCode = UInt32(rawKeyCode)
            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

            if !isSwitcherOpen {
                let triggerMatch = WindowSwitcherEngine.matchTrigger(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    trigger: configuration.triggerShortcut
                )
                if triggerMatch.matched {
                    let reverse = triggerMatch.reverse
                    Task { @MainActor [weak self] in
                        self?.onTrigger?(reverse)
                    }
                    return .consume
                }
                return .passThrough
            }

            // Switcher HUD is currently open: handle trigger cycling, arrows, and quick actions.
            let triggerMatch = WindowSwitcherEngine.matchTrigger(
                keyCode: keyCode,
                modifiers: modifiers,
                trigger: configuration.triggerShortcut
            )
            if triggerMatch.matched {
                onKeyCommand?(triggerMatch.reverse ? .cyclePrevious : .cycleNext)
                return .consume
            }

            // Allow bare Tab / Shift+Tab cycling when opened manually from the popover.
            if !confirmOnModifierRelease && keyCode == 48 {
                if modifiers.isEmpty {
                    onKeyCommand?(.cycleNext)
                    return .consume
                }
                if modifiers == .shift {
                    onKeyCommand?(.cyclePrevious)
                    return .consume
                }
            }

            switch keyCode {
            case 53: // Escape
                onKeyCommand?(.cancel)
            case 36, 76, 49: // Return, Keypad Enter, Space
                if !isAutoRepeat {
                    onKeyCommand?(.confirm)
                }
            case 123: // Left Arrow
                onKeyCommand?(.moveLeft)
            case 124: // Right Arrow
                onKeyCommand?(.moveRight)
            case 126: // Up Arrow
                onKeyCommand?(.moveUp)
            case 125: // Down Arrow
                onKeyCommand?(.moveDown)
            case 13: // W — Close window
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.close))
                }
            case 46: // M — Minimize window
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.minimize))
                }
            case 4: // H — Hide app
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.hideApp))
                }
            case 12: // Q — Quit app
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.quitApp))
                }
            default:
                break
            }

            // Swallow keystrokes while the HUD is open so background apps are not affected.
            return .consume

        default:
            return .passThrough
        }
    }

    static func modifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.maskCommand)   { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        return result
    }
}
