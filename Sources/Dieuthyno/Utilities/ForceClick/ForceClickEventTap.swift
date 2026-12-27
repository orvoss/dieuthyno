import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore

/// Translates Force Touch Stage 2 clicks into middle clicks through two `EventTapHub` channels.
///
/// Uses a two-channel design for minimal energy usage:
/// 1. A click registration on `.pointer` stays live and listens only to `leftMouseDown` / `leftMouseUp`
///    (zero extra wakeups during cursor movement, scrolling, swiping, or pinching).
/// 2. A pressure registration on `.gesture` listens to `leftMouseDragged`, `gesture` (29), and
///    `pressure` (34). The channel is paused via `EventTapHub.setChannelPaused` **except** while an
///    active left click can still trigger or suppress a Force Click, so the Mach port is never torn
///    down on every click and trackpad gestures never wake us at idle.
///
/// Must be created, configured, started, and stopped on the main thread.
@MainActor
public final class ForceClickEventTap {
    private nonisolated static let gestureRawValue: UInt32 = UInt32(NSEvent.EventType.gesture.rawValue)   // 29
    private nonisolated static let pressureRawValue: UInt32 = UInt32(NSEvent.EventType.pressure.rawValue) // 34

    /// Holds workspace observer tokens so the nonisolated `deinit` can hand them to the main actor.
    private final class ObserverBox: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []
    }

    /// Stable `EventTapHub` registration identifiers (unique per instance).
    private nonisolated let clickHubID = "forceClick.click.\(UUID().uuidString)"
    private nonisolated let pressureHubID = "forceClick.pressure.\(UUID().uuidString)"
    private nonisolated let observerBox = ObserverBox()

    private var isRegistered = false
    private var isPointerChannelLive = false
    private var isGestureChannelLive = false
    private var isPressureTapEnabled = false

    private var stateMachine = ForceClickStateMachine()
    private var frontmostBundleIdentifier: String?
    private var activePressBundleIdentifier: String?
    private var pressOrigin: CGPoint?
    private var lastMouseLocation: CGPoint?

    public var configuration: ForceClickConfiguration {
        didSet {
            if !configuration.isEnabled {
                resetPressTracking()
            }
        }
    }

    public var onMiddleClickEmitted: (() -> Void)?
    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    public init(configuration: ForceClickConfiguration) {
        self.configuration = configuration
        self.frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        installWorkspaceObservers()
    }

    deinit {
        // `EventTapHub` / `NSWorkspace` are main-actor isolated; hop with Sendable copies only.
        let clickID = clickHubID
        let pressureID = pressureHubID
        let box = observerBox
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .pointer, id: clickID)
            EventTapHub.shared.unregister(channel: .gesture, id: pressureID)
            for token in box.tokens {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
            }
            box.tokens.removeAll()
        }
    }

    @discardableResult
    public func start() -> Bool {
        assert(Thread.isMainThread, "ForceClickEventTap.start() must be called on the main thread.")
        if isRunning {
            return true
        }

        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        resetPressTracking()

        let clickMask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.leftMouseDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.leftMouseUp.rawValue))

        let pressureMask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.leftMouseDragged.rawValue)) |
            (CGEventMask(1) << UInt64(Self.gestureRawValue)) |
            (CGEventMask(1) << UInt64(Self.pressureRawValue))

        // Keep the pressure/gesture channel paused while idle so trackpad gestures never wake us.
        isPressureTapEnabled = false
        EventTapHub.shared.setChannelPaused(true, channel: .gesture)
        isRegistered = true
        isPointerChannelLive = false
        isGestureChannelLive = false

        let clickRunning = EventTapHub.shared.register(
            channel: .pointer,
            id: clickHubID,
            priority: 20,
            eventMask: clickMask,
            passesSyntheticEvents: false,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(channel: .pointer, running: running)
            },
            onTapDisabled: { [weak self] in
                self?.resetPressTracking()
            },
            handler: { [weak self] type, event in
                self?.handleClickEvent(type: type, event: event) ?? .passThrough
            }
        )

        guard clickRunning else {
            teardownRegistrations()
            isRunning = false
            return false
        }
        isPointerChannelLive = true

        let pressureRunning = EventTapHub.shared.register(
            channel: .gesture,
            id: pressureHubID,
            priority: 20,
            eventMask: pressureMask,
            passesSyntheticEvents: false,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(channel: .gesture, running: running)
            },
            onTapDisabled: { [weak self] in
                self?.resetPressTracking()
            },
            handler: { [weak self] type, event in
                self?.handlePressureEvent(type: type, event: event) ?? .passThrough
            }
        )

        guard pressureRunning else {
            teardownRegistrations()
            isRunning = false
            return false
        }
        isGestureChannelLive = true

        isRunning = true
        return true
    }

    public func stop() {
        teardownRegistrations()

        stateMachine.reset()
        activePressBundleIdentifier = nil
        pressOrigin = nil
        lastMouseLocation = nil

        isRunning = false
    }

    private func teardownRegistrations() {
        isRegistered = false
        isPointerChannelLive = false
        isGestureChannelLive = false
        isPressureTapEnabled = false
        EventTapHub.shared.unregister(channel: .gesture, id: pressureHubID)
        EventTapHub.shared.unregister(channel: .pointer, id: clickHubID)
        EventTapHub.shared.setChannelPaused(true, channel: .gesture)
    }

    /// Called by `EventTapHub` when either shared channel is created, lost, or recovered.
    private func hubTapRunningChanged(channel: EventTapHub.Channel, running: Bool) {
        guard isRegistered else { return }
        switch channel {
        case .pointer:
            isPointerChannelLive = running
        case .gesture:
            isGestureChannelLive = running
        case .keyboard:
            return
        }

        let live = isPointerChannelLive && isGestureChannelLive
        if !live && isRunning {
            resetPressTracking()
        }
        // While `start()` is still registering the second channel, wait for it before reporting running.
        if live || isRunning {
            isRunning = live
        }
    }

    private func resetPressTracking() {
        stateMachine.reset()
        activePressBundleIdentifier = nil
        pressOrigin = nil
        lastMouseLocation = nil
        setPressureTapEnabled(false)
    }

    private func setPressureTapEnabled(_ enabled: Bool) {
        guard enabled != isPressureTapEnabled else { return }
        isPressureTapEnabled = enabled
        if isRegistered {
            EventTapHub.shared.setChannelPaused(!enabled, channel: .gesture)
        }
    }

    private func syncPressureTapState() {
        setPressureTapEnabled(configuration.isEnabled && stateMachine.needsActiveGestureMonitoring)
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter

        let activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.frontmostBundleIdentifier = bundleID
            }
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recoverAfterSystemResume()
            }
        }

        let sessionObserver = center.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recoverAfterSystemResume()
            }
        }

        observerBox.tokens = [activateObserver, wakeObserver, sessionObserver]
    }

    private func recoverAfterSystemResume() {
        resetPressTracking()
        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        guard isRunning else { return }

        // Always keep the pressure/gesture channel paused until the next left-click begins.
        isPressureTapEnabled = false
        EventTapHub.shared.setChannelPaused(true, channel: .gesture)

        // `EventTapHub` re-enables tapped channels on `.tapDisabledBy*`; only rebuild if a channel died.
        if !EventTapHub.shared.isChannelRunning(.pointer) || !EventTapHub.shared.isChannelRunning(.gesture) {
            stop()
            _ = start()
        }
    }

    private func handleClickEvent(
        type: CGEventType,
        event: CGEvent
    ) -> EventTapHub.Disposition {
        guard configuration.isEnabled else {
            return .passThrough
        }

        switch type {
        case .leftMouseDown:
            let loc = event.location
            pressOrigin = loc
            lastMouseLocation = loc
            activePressBundleIdentifier = nil

            if configuration.disableDuringScreenCapture,
               isFastScreenCaptureActive() {
                // O(1) screen-capture fast path (own overlay or known frontmost screenshot app).
                // Full WindowServer window-list inspection is deferred to Stage 2 pressure so
                // normal OS-wide left clicks never incur CGWindowListCopyWindowInfo IPC.
                resetPressTracking()
                return .passThrough
            }

            let timestamp = Double(event.timestamp) / 1_000_000_000.0
            let decision = stateMachine.process(
                event: .leftMouseDown(
                    location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                    timestamp: timestamp
                ),
                configuration: configuration,
                // Defer excluded-app window lookup until Stage 2 pressure actually fires so
                // normal left clicks never pay for a WindowServer window-list IPC call.
                frontmostBundleIdentifier: nil
            )
            syncPressureTapState()
            return apply(decision: decision, to: event)

        case .leftMouseUp:
            guard stateMachine.phase != .idle else {
                activePressBundleIdentifier = nil
                pressOrigin = nil
                setPressureTapEnabled(false)
                return .passThrough
            }

            let loc = event.location
            lastMouseLocation = loc
            let timestamp = Double(event.timestamp) / 1_000_000_000.0
            let bundleID = activePressBundleIdentifier
            activePressBundleIdentifier = nil
            pressOrigin = nil

            let decision = stateMachine.process(
                event: .leftMouseUp(
                    location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                    timestamp: timestamp
                ),
                configuration: configuration,
                frontmostBundleIdentifier: bundleID
            )
            syncPressureTapState()
            return apply(decision: decision, to: event)

        default:
            return .passThrough
        }
    }

    private func handlePressureEvent(
        type: CGEventType,
        event: CGEvent
    ) -> EventTapHub.Disposition {
        // Ultra-cheap idle guard: avoid NSEvent bridging or struct work for any queued event
        // that arrives just as we pause the gesture channel again.
        guard isPressureTapEnabled,
              configuration.isEnabled,
              stateMachine.needsActiveGestureMonitoring
        else {
            return .passThrough
        }

        let timestamp = Double(event.timestamp) / 1_000_000_000.0
        guard let inputEvent = translatePressureOrDragEvent(type: type, event: event, timestamp: timestamp) else {
            return .passThrough
        }

        // Resolve screen-capture suppression and excluded app once a Stage 2 pressure event arrives.
        let targetBundleID: String?
        if case .pressure(let stage, _, let loc, _) = inputEvent,
           stage >= 2,
           // Once armed or aborted the answer cannot change the outcome; skip the window-list read.
           case .pressed = stateMachine.phase,
           configuration.disableDuringScreenCapture || !configuration.excludedBundleIdentifiers.isEmpty {
            let lookupCGPoint = pressOrigin ?? CGPoint(x: loc.x, y: loc.y)
            let lookupPoint = PointerPoint(x: Double(lookupCGPoint.x), y: Double(lookupCGPoint.y))
            let windows = Self.windowSnapshots(containing: lookupPoint)

            if configuration.disableDuringScreenCapture {
                let activeFrontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    ?? frontmostBundleIdentifier
                if ForceClickScreenCaptureDetector.isScreenCaptureActive(
                    at: lookupPoint,
                    windows: windows,
                    displayBounds: Self.activeDisplayBounds(),
                    frontmostBundleIdentifier: activeFrontmost,
                    isOwnRegionSelectionActive: RegionSelectionOverlayController.isAnySelectionActive
                ) {
                    resetPressTracking()
                    return .passThrough
                }
            }

            if !configuration.excludedBundleIdentifiers.isEmpty {
                if activePressBundleIdentifier == nil {
                    activePressBundleIdentifier = ForceClickScreenCaptureDetector.topmostBundleIdentifier(
                        at: lookupPoint,
                        windows: windows
                    )
                        ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                        ?? frontmostBundleIdentifier
                }
                targetBundleID = activePressBundleIdentifier
            } else {
                targetBundleID = nil
            }
        } else {
            targetBundleID = activePressBundleIdentifier
        }

        let decision = stateMachine.process(
            event: inputEvent,
            configuration: configuration,
            frontmostBundleIdentifier: targetBundleID
        )
        syncPressureTapState()
        return apply(decision: decision, to: event)
    }

    private func apply(decision: ForceClickDecision, to event: CGEvent) -> EventTapHub.Disposition {
        if let target = decision.emitMiddleClickAt {
            postMiddleClick(at: CGPoint(x: target.x, y: target.y), flags: event.flags)
            Task { @MainActor [weak self] in
                self?.onMiddleClickEmitted?()
            }
        }

        if decision.performHapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }

        return decision.consumeOriginalEvent ? .consume : .passThrough
    }

    private func translatePressureOrDragEvent(
        type: CGEventType,
        event: CGEvent,
        timestamp: TimeInterval
    ) -> ForceClickInputEvent? {
        if type == .leftMouseDragged {
            let loc = event.location
            lastMouseLocation = loc
            return .leftMouseDragged(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )
        }

        if type.rawValue == Self.pressureRawValue || type.rawValue == Self.gestureRawValue {
            // Only access `.stage` and `.pressure` after verifying `nsEvent.type == .pressure`;
            // AppKit raises an exception if `.stage` is accessed on non-pressure events.
            guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .pressure else {
                return nil
            }
            let rawLoc = event.location
            let loc = rawLoc == .zero ? (lastMouseLocation ?? CGEvent(source: nil)?.location ?? rawLoc) : rawLoc
            return .pressure(
                stage: nsEvent.stage,
                pressure: Double(nsEvent.pressure),
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )
        }

        return nil
    }

    /// O(1) screen-capture check safe for every `leftMouseDown` (zero WindowServer IPC).
    /// Full window-list overlay detection runs only when a Stage 2 pressure event arrives.
    private func isFastScreenCaptureActive() -> Bool {
        if RegionSelectionOverlayController.isAnySelectionActive {
            return true
        }

        return ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: frontmostBundleIdentifier,
            ownerName: nil
        )
    }

    /// Collects front-to-back on-screen window snapshots covering `point`, stopping once the first
    /// normal third-party application window under `point` has been recorded.
    private nonisolated static func windowSnapshots(containing point: PointerPoint) -> [ForceClickWindowSnapshot] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let cgPoint = CGPoint(x: point.x, y: point.y)
        var bundleCache: [pid_t: String] = [:]
        var snapshots: [ForceClickWindowSnapshot] = []
        snapshots.reserveCapacity(8)

        for windowInfo in infoList {
            guard let pidNumber = windowInfo[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let layer = (windowInfo[kCGWindowLayer as String] as? Int) ?? 0
            if layer < 0 {
                continue
            }

            guard let boundsDict = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  !bounds.isEmpty,
                  bounds.contains(cgPoint)
            else {
                continue
            }

            let pid = pid_t(pidNumber.int32Value)
            let alpha = (windowInfo[kCGWindowAlpha as String] as? Double) ?? 1.0
            let ownerName = windowInfo[kCGWindowOwnerName as String] as? String
            let isOwn = (pid == ownPID)

            let bundleID: String?
            if let cached = bundleCache[pid] {
                bundleID = cached.isEmpty ? nil : cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundleCache[pid] = resolved
                bundleID = resolved.isEmpty ? nil : resolved
            }

            snapshots.append(
                ForceClickWindowSnapshot(
                    ownerPID: pid,
                    ownerName: ownerName,
                    bundleIdentifier: bundleID,
                    layer: layer,
                    alpha: alpha,
                    bounds: ForceClickRect(
                        x: Double(bounds.origin.x),
                        y: Double(bounds.origin.y),
                        width: Double(bounds.size.width),
                        height: Double(bounds.size.height)
                    ),
                    isOwnProcess: isOwn
                )
            )

            // No need to inspect windows buried beneath the topmost visible normal application window.
            if layer == 0, alpha > 0, !isOwn {
                break
            }
        }

        return snapshots
    }

    /// Returns active display bounds in Quartz global coordinates (top-left origin),
    /// matching `CGEvent.location` and `kCGWindowBounds`.
    private nonisolated static func activeDisplayBounds() -> [ForceClickRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIDs, &count) == .success else {
            return []
        }
        return displayIDs.prefix(Int(count)).map { displayID in
            let rect = CGDisplayBounds(displayID)
            return ForceClickRect(
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                width: Double(rect.size.width),
                height: Double(rect.size.height)
            )
        }
    }

    private func postMiddleClick(at location: CGPoint, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let down = CGEvent(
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

        down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        if configuration.preserveModifierKeys {
            let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
            let preserved = flags.intersection(modifierMask)
            down.flags = preserved
            up.flags = preserved
        } else {
            down.flags = []
            up.flags = []
        }

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
