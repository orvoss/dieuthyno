import CoreGraphics
import Foundation

/// Centralized `CGEventTap` multiplexer consolidating mouse and keyboard event taps onto shared
/// Mach ports on the main `CFRunLoop`.
///
/// Centralizes:
/// - `DieuthynoSyntheticEvent.tag` filtering so synthetic events never loop between utilities
/// - `.tapDisabledByTimeout` / `.tapDisabledByUserInput` recovery with `CGEvent.tapIsEnabled` verification
/// - Clean `CFRunLoopRemoveSource` + `CGEvent.tapEnable(enable: false)` + `CFMachPortInvalidate` teardown
@MainActor
public final class EventTapHub {
    public enum Channel: String, Hashable, Sendable {
        case keyboard
        case pointer
        /// Dedicated high-frequency gesture/pressure channel that can be paused/resumed
        /// via `setChannelPaused` without destroying the Mach port on every click.
        case gesture
    }

    public enum Disposition: @unchecked Sendable {
        case passThrough
        case consume
        case replace(CGEvent)
    }

    private struct Registration {
        let id: String
        let priority: Int
        let eventMask: CGEventMask
        let passesSyntheticEvents: Bool
        let handler: @MainActor (CGEventType, CGEvent) -> Disposition
        let onTapRunningChanged: (@MainActor (Bool) -> Void)?
        let onTapDisabled: (@MainActor () -> Void)?
        let sequence: UInt64
    }

    private final class ChannelState {
        let channel: Channel
        var registrations: [Registration] = []
        nonisolated(unsafe) var eventTap: CFMachPort?
        nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
        var activeMask: CGEventMask = 0
        var isRunning: Bool = false
        var isPaused: Bool = false

        init(channel: Channel) {
            self.channel = channel
        }
    }

    public static let shared = EventTapHub()

    private var states: [Channel: ChannelState] = [
        .keyboard: ChannelState(channel: .keyboard),
        .pointer: ChannelState(channel: .pointer),
        .gesture: ChannelState(channel: .gesture)
    ]
    private var nextSequence: UInt64 = 1

    private init() {}

    /// Registers an event-tap handler on `channel` for `eventMask`.
    /// Returns `true` if the underlying `CGEventTap` is active.
    @discardableResult
    public func register(
        channel: Channel,
        id: String,
        priority: Int = 50,
        eventMask: CGEventMask,
        passesSyntheticEvents: Bool = false,
        onTapRunningChanged: (@MainActor (Bool) -> Void)? = nil,
        onTapDisabled: (@MainActor () -> Void)? = nil,
        handler: @escaping @MainActor (CGEventType, CGEvent) -> Disposition
    ) -> Bool {
        guard let state = states[channel] else { return false }

        state.registrations.removeAll { $0.id == id }
        let seq = nextSequence
        nextSequence &+= 1
        state.registrations.append(
            Registration(
                id: id,
                priority: priority,
                eventMask: eventMask,
                passesSyntheticEvents: passesSyntheticEvents,
                handler: handler,
                onTapRunningChanged: onTapRunningChanged,
                onTapDisabled: onTapDisabled,
                sequence: seq
            )
        )
        state.registrations.sort {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.sequence < $1.sequence
        }

        reconcileTap(for: state)
        return state.isRunning
    }

    public func unregister(channel: Channel, id: String) {
        guard let state = states[channel] else { return }
        let beforeCount = state.registrations.count
        state.registrations.removeAll { $0.id == id }
        guard state.registrations.count != beforeCount else { return }
        reconcileTap(for: state)
    }

    public func isChannelRunning(_ channel: Channel) -> Bool {
        states[channel]?.isRunning ?? false
    }

    /// Pauses or resumes event delivery on a channel via `CGEvent.tapEnable` without tearing down
    /// the underlying Mach port (ideal for on-demand pressure/gesture taps during an active press).
    public func setChannelPaused(_ paused: Bool, channel: Channel) {
        guard let state = states[channel] else { return }
        guard state.isPaused != paused else { return }
        state.isPaused = paused
        if let tap = state.eventTap {
            CGEvent.tapEnable(tap: tap, enable: !paused)
        }
    }

    // MARK: - Tap Lifecycle

    private func reconcileTap(for state: ChannelState) {
        let combinedMask = state.registrations.reduce(CGEventMask(0)) { $0 | $1.eventMask }
        guard combinedMask != 0 else {
            teardownTap(for: state)
            return
        }

        if state.eventTap != nil && state.activeMask == combinedMask && state.isRunning {
            return
        }

        let wasRunning = state.isRunning
        teardownTap(for: state, notify: false)

        let userInfo = Unmanaged.passUnretained(state).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: combinedMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            DieuthynoLog.eventTap.error("Failed to create EventTapHub tap for channel \(state.channel.rawValue, privacy: .public)")
            reportRebuildFailure(for: state, wasRunning: wasRunning)
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            reportRebuildFailure(for: state, wasRunning: wasRunning)
            return
        }

        state.eventTap = tap
        state.runLoopSource = source
        state.activeMask = combinedMask
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        if state.isPaused {
            CGEvent.tapEnable(tap: tap, enable: false)
            setRunning(true, for: state)
        } else {
            CGEvent.tapEnable(tap: tap, enable: true)
            let enabled = CGEvent.tapIsEnabled(tap: tap)
            if !enabled {
                teardownTap(for: state, notify: false)
                reportRebuildFailure(for: state, wasRunning: wasRunning)
                return
            }
            setRunning(true, for: state)
        }
    }

    private func teardownTap(for state: ChannelState, notify: Bool = true) {
        if let source = state.runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            state.runLoopSource = nil
        }
        if let tap = state.eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            state.eventTap = nil
        }
        state.activeMask = 0
        if notify {
            setRunning(false, for: state)
        } else {
            state.isRunning = false
        }
    }

    /// The silent teardown before a rebuild already cleared `isRunning`, so `setRunning(false)` would
    /// see no change and subscribers would never learn that the tap is gone.
    private func reportRebuildFailure(for state: ChannelState, wasRunning: Bool) {
        guard wasRunning else { return }
        for reg in state.registrations {
            reg.onTapRunningChanged?(false)
        }
    }

    private func setRunning(_ running: Bool, for state: ChannelState) {
        let changed = state.isRunning != running
        state.isRunning = running
        guard changed else { return }
        for reg in state.registrations {
            reg.onTapRunningChanged?(running)
        }
    }

    private func handleEvent(
        for state: ChannelState,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            for reg in state.registrations {
                reg.onTapDisabled?()
            }
            if let tap = state.eventTap, !state.isPaused {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    DieuthynoLog.eventTap.warning("EventTapHub channel \(state.channel.rawValue, privacy: .public) remained disabled after re-enable attempt")
                    teardownTap(for: state)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let isSynthetic = event.getIntegerValueField(.eventSourceUserData) == DieuthynoSyntheticEvent.tag
        let typeBit: CGEventMask = (type.rawValue < 64) ? (CGEventMask(1) << CGEventMask(type.rawValue)) : 0
        var currentEvent = event

        for reg in state.registrations {
            if typeBit != 0 && (reg.eventMask & typeBit) == 0 {
                continue
            }
            if isSynthetic && !reg.passesSyntheticEvents {
                continue
            }
            switch reg.handler(type, currentEvent) {
            case .passThrough:
                continue
            case .consume:
                return nil
            case .replace(let replacement):
                currentEvent = replacement
                return Unmanaged.passRetained(replacement)
            }
        }

        return Unmanaged.passUnretained(currentEvent)
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let state = Unmanaged<ChannelState>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            EventTapHub.shared.handleEvent(for: state, type: type, event: event)
        }
    }
}
