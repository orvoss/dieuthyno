import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import DieuthynoCore

/// `EventTapHub`-backed keyboard handler that intercepts `⌘Q` when Hold-⌘Q is enabled, swallows early presses
/// while displaying a smooth hold progress HUD, and commits quit once the hold duration elapses.
/// Uses zero idle timers; a short progress task runs only during an active hold.
@MainActor
public final class HoldCmdQEventTap {
    /// Fallback macOS virtual key code for ANSI Q (`kVK_ANSI_Q`) when character lookup is unavailable.
    private static let fallbackKeyCodeQ: Int64 = 12

    public var configuration: QuickSystemTogglesConfiguration {
        didSet {
            if !configuration.isEnabled || !configuration.holdCmdQEnabled {
                cancelActiveHold(notify: true)
            }
        }
    }

    public var onTapRunningChanged: ((Bool) -> Void)?
    public var onHoldProgress: ((_ appName: String, _ appIcon: NSImage?, _ progress: Double) -> Void)?
    public var onHoldCancelled: (() -> Void)?
    public var onHoldCommitted: ((_ bundleID: String, _ appName: String, _ appIcon: NSImage?) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    /// Stable `EventTapHub` registration identifier (unique per instance).
    private nonisolated let hubID = "holdCmdQ.\(UUID().uuidString)"
    private nonisolated(unsafe) var progressTask: Task<Void, Never>?
    private var stateMachine = HoldCmdQStateMachine()
    private var activeTargetPID: pid_t?
    private var activeTargetIcon: NSImage?
    private var activeKeyCode: Int64?

    public init(configuration: QuickSystemTogglesConfiguration) {
        self.configuration = configuration
    }

    deinit {
        progressTask?.cancel()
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
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.flagsChanged.rawValue))

        let running = EventTapHub.shared.register(
            channel: .keyboard,
            id: hubID,
            priority: 40,
            eventMask: mask,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(running)
            },
            onTapDisabled: { [weak self] in
                self?.cancelActiveHold(notify: true)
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
        cancelActiveHold(notify: true)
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
        cancelActiveHold(notify: true)
        isRunning = false
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> EventTapHub.Disposition {
        guard configuration.isEnabled && configuration.holdCmdQEnabled else {
            cancelActiveHold(notify: true)
            return .passThrough
        }

        switch type {
        case .keyDown:
            return handleKeyDown(event)

        case .keyUp:
            return handleKeyUp(event)

        case .flagsChanged:
            return handleFlagsChanged(event)

        default:
            return .passThrough
        }
    }

    private func handleKeyDown(_ event: CGEvent) -> EventTapHub.Disposition {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard Self.isQuitKeyEvent(event) && Self.isPureCommandShortcut(event.flags) else {
            if stateMachine.phase != .idle {
                cancelActiveHold(notify: true)
            }
            return .passThrough
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName ?? bundleID ?? "App"
        let uptime = ProcessInfo.processInfo.systemUptime
        let wasHolding = isCurrentlyHolding

        let decision = stateMachine.handleKeyDown(
            bundleIdentifier: bundleID,
            appName: appName,
            isRepeat: isRepeat,
            uptime: uptime,
            configuration: configuration
        )

        switch decision {
        case .passThrough:
            stopProgressTask()
            clearTargetMetadata()
            if wasHolding {
                onHoldCancelled?()
            }
            return .passThrough

        case .beganHolding(_, let resolvedName, _):
            activeTargetPID = frontApp?.processIdentifier
            activeTargetIcon = frontApp?.icon
            activeKeyCode = keyCode
            onHoldProgress?(resolvedName, activeTargetIcon, 0)
            startProgressTask()
            return .consume

        case .continueHolding(_, let resolvedName, let progress):
            onHoldProgress?(resolvedName, activeTargetIcon, progress)
            return .consume

        case .commitQuit(let targetBundleID, let resolvedName):
            commitQuit(bundleID: targetBundleID, appName: resolvedName)
            return .consume

        case .alreadyTriggered:
            return .consume
        }
    }

    private func handleKeyUp(_ event: CGEvent) -> EventTapHub.Disposition {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let matchesQuitKey = activeKeyCode.map { $0 == keyCode } ?? Self.isQuitKeyEvent(event)
        guard matchesQuitKey else {
            return .passThrough
        }

        let wasHolding = isCurrentlyHolding
        let wasActive = stateMachine.handleKeyUp()
        stopProgressTask()
        clearTargetMetadata()
        if wasHolding {
            onHoldCancelled?()
        }
        return wasActive ? .consume : .passThrough
    }

    private func handleFlagsChanged(_ event: CGEvent) -> EventTapHub.Disposition {
        let commandPressed = event.flags.contains(.maskCommand)
        if !commandPressed {
            let wasHolding = isCurrentlyHolding
            _ = stateMachine.handleFlagsChanged(commandPressed: false)
            stopProgressTask()
            clearTargetMetadata()
            if wasHolding {
                onHoldCancelled?()
            }
        }
        return .passThrough
    }

    // MARK: - Hold Progress & Quit Commit

    private var isCurrentlyHolding: Bool {
        if case .holding = stateMachine.phase {
            return true
        }
        return false
    }

    private func startProgressTask() {
        stopProgressTask()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                if let expectedPID = self.activeTargetPID,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                    self.cancelActiveHold(notify: true)
                    return
                }
                let uptime = ProcessInfo.processInfo.systemUptime
                guard let decision = self.stateMachine.tick(atUptime: uptime) else {
                    self.stopProgressTask()
                    return
                }
                switch decision {
                case .continueHolding(_, let appName, let progress):
                    self.onHoldProgress?(appName, self.activeTargetIcon, progress)
                case .commitQuit(let bundleID, let appName):
                    self.commitQuit(bundleID: bundleID, appName: appName)
                    return
                case .passThrough, .beganHolding, .alreadyTriggered:
                    break
                }
            }
        }
    }

    private func stopProgressTask() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func cancelActiveHold(notify: Bool) {
        let wasHolding = isCurrentlyHolding
        _ = stateMachine.cancel()
        stopProgressTask()
        clearTargetMetadata()
        if notify && wasHolding {
            onHoldCancelled?()
        }
    }

    private func clearTargetMetadata() {
        activeTargetPID = nil
        activeTargetIcon = nil
        activeKeyCode = nil
    }

    private func commitQuit(bundleID: String, appName: String) {
        stopProgressTask()
        let targetPID = activeTargetPID
        let targetIcon = activeTargetIcon
        let targetKeyCode = activeKeyCode ?? Self.fallbackKeyCodeQ
        clearTargetMetadata()

        onHoldCommitted?(bundleID, appName, targetIcon)

        let targetApp: NSRunningApplication?
        if let targetPID,
           let appByPID = NSRunningApplication(processIdentifier: targetPID),
           !appByPID.isTerminated,
           appByPID.bundleIdentifier?.lowercased() == bundleID {
            targetApp = appByPID
        } else if let front = NSWorkspace.shared.frontmostApplication,
                  !front.isTerminated,
                  front.bundleIdentifier?.lowercased() == bundleID {
            targetApp = front
        } else {
            targetApp = nil
        }

        if let targetApp, targetApp.terminate() {
            return
        }

        postSyntheticCmdQ(keyCode: CGKeyCode(targetKeyCode))
    }

    private func postSyntheticCmdQ(keyCode: CGKeyCode) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private static func isQuitKeyEvent(_ event: CGEvent) -> Bool {
        if let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers, !characters.isEmpty {
            return characters.lowercased() == "q"
        }
        return event.getIntegerValueField(.keyboardEventKeycode) == fallbackKeyCodeQ
    }

    private static func isPureCommandShortcut(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskCommand)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskControl)
            && !flags.contains(.maskShift)
    }
}
