import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore

/// Parsed macOS media key event from `NX_SYSDEFINED`.
public struct DisplayMediaKeyEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case brightnessUp
        case brightnessDown
        case volumeUp
        case volumeDown
        case volumeMute
    }

    public let kind: Kind
    public let fineStep: Bool

    public init(kind: Kind, fineStep: Bool) {
        self.kind = kind
        self.fineStep = fineStep
    }
}

/// Display-control front end for the shared `MediaKeyCoordinator` tap: external monitors respond
/// natively to Apple keyboard brightness/volume keys. The coordinator owns the `CGEventTap`
/// (including self-healing and key-up swallowing); this type only maps and forwards events.
@MainActor
public final class DisplayMediaKeyEventTap {
    private static let handlerID = "dieuthyno.displayControl.mediaKeys"
    private static let observerID = "dieuthyno.displayControl.mediaKeys.running"

    /// Return `true` from this callback if the event was handled for an external display (swallowing it),
    /// or `false` to pass it through to macOS natively (e.g. for the built-in display or AirPods).
    public var onMediaKey: ((DisplayMediaKeyEvent) -> Bool)?
    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    public init() {}

    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }

        let coordinator = MediaKeyCoordinator.shared
        coordinator.addTapRunningObserver(id: Self.observerID) { [weak self] running in
            self?.isRunning = running
        }
        let running = coordinator.registerHandler(
            id: Self.handlerID,
            priority: .externalDisplay,
            prefersHIDTap: false
        ) { [weak self] event in
            self?.handle(event) ?? false
        }

        if !running {
            coordinator.unregisterHandler(id: Self.handlerID)
            coordinator.removeTapRunningObserver(id: Self.observerID)
        }
        isRunning = running
        return running
    }

    public func stop() {
        let coordinator = MediaKeyCoordinator.shared
        coordinator.removeTapRunningObserver(id: Self.observerID)
        coordinator.unregisterHandler(id: Self.handlerID)
        isRunning = false
    }

    // MARK: - Event Handling

    private func handle(_ event: SystemMediaKeyEvent) -> Bool {
        guard event.isKeyDown else { return false }

        let kind: DisplayMediaKeyEvent.Kind
        switch event.keyType {
        case .brightnessUp:
            kind = .brightnessUp
        case .brightnessDown:
            kind = .brightnessDown
        case .soundUp:
            kind = .volumeUp
        case .soundDown:
            kind = .volumeDown
        case .mute:
            kind = .volumeMute
        case .keyboardBrightnessUp, .keyboardBrightnessDown:
            return false
        }

        let displayEvent = DisplayMediaKeyEvent(kind: kind, fineStep: event.option && event.shift)
        return onMediaKey?(displayEvent) ?? false
    }
}
