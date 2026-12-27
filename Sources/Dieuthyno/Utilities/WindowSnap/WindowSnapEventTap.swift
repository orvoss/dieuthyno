import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import DieuthynoCore

/// `AXUIElement` is a thread-safe CF object but is not annotated `Sendable`; this carrier lets
/// elements cross into the background AX worker.
private struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

/// Serial background worker that keeps synchronous Accessibility IPC out of the event-tap callback.
/// `submitLatest` coalesces: only the newest pending job runs, so rapid mouse moves never pile up.
/// `submitBarrier` jobs always run, in order, after everything already submitted.
private final class AXUpdateWorker: @unchecked Sendable {
    typealias Job = @Sendable () -> Void

    private let queue = DispatchQueue(label: "com.orvoss.dieuthyno.windowSnap.ax", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Job?
    private var drainScheduled = false

    func submitLatest(_ job: @escaping Job) {
        lock.lock()
        pending = job
        let shouldSchedule = !drainScheduled
        drainScheduled = true
        lock.unlock()
        if shouldSchedule {
            queue.async { [self] in drain() }
        }
    }

    func submitBarrier(_ job: @escaping Job) {
        queue.async { [self] in
            drain()
            job()
        }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let job = pending else {
                drainScheduled = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            job()
        }
    }
}

/// `EventTapHub`-backed pointer handler powering EasyMove+Resize modifier window dragging/resizing
/// and optional drag-to-edge snapping. Listens ONLY to mouse button/drag events (never `mouseMoved`).
@MainActor
public final class WindowSnapEventTap {
    private enum ResizeButton {
        case left
        case right
    }

    private enum ActiveGesture {
        case modifierMove(window: AXUIElement, initialPointer: WindowPoint, initialFrame: WindowRect)
        case modifierResize(
            window: AXUIElement,
            button: ResizeButton,
            anchor: ResizeAnchor,
            initialPointer: WindowPoint,
            initialFrame: WindowRect,
            enhancedUIApp: AXUIElement?
        )
        case pendingWindowDrag(startPointer: WindowPoint)
        case watchingWindowDrag(
            window: AXUIElement,
            pid: pid_t,
            bundleID: String?,
            initialFrame: WindowRect,
            didMoveWindow: Bool,
            stationaryChecks: Int,
            activeZone: WindowSnapAction?,
            activeTargetRect: WindowRect?
        )
    }

    public var configuration: WindowSnapConfiguration {
        didSet {
            if !configuration.isEnabled {
                cancelActiveGesture()
            }
        }
    }

    public var onTapRunningChanged: ((Bool) -> Void)?
    public var onEdgePreviewChanged: ((WindowRect?, Double) -> Void)?
    public var onEdgeSnapCommitted: ((AXUIElement, pid_t, WindowSnapAction, WindowRect, WindowRect) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    private let windowController: AccessibilityWindowController
    /// Stable `EventTapHub` registration identifier (unique per instance).
    private nonisolated let hubID = "windowSnap.\(UUID().uuidString)"
    private var activeGesture: ActiveGesture?
    private var lastEdgeCheckUptime: Double = 0
    private var lastResizeUpdateUptime: Double = 0
    private let axWorker = AXUpdateWorker()
    /// Bumped whenever a gesture ends/cancels/starts so late async AX results can be discarded.
    private var gestureGeneration: UInt64 = 0
    private var resolveInFlightGeneration: UInt64?
    private var pollInFlightGeneration: UInt64?
    private var latestDragPointer = WindowPoint(x: 0, y: 0)
    /// Window bounds read at mouse-down, before the drag can move anything.
    private var pressBoundsTask: Task<(id: CGWindowID, frame: WindowRect)?, Never>?
    /// Pre-drag frame of the watched window, used as the frame `Restore` returns to.
    private var dragRestoreFrame: WindowRect?

    public init(configuration: WindowSnapConfiguration, windowController: AccessibilityWindowController) {
        self.configuration = configuration
        self.windowController = windowController
    }

    deinit {
        // `EventTapHub` is main-actor isolated; hop with a Sendable copy of the id only.
        let id = hubID
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .pointer, id: id)
        }
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning {
            return true
        }

        // Mouse button / drag events only (never `mouseMoved`) on the shared pointer channel.
        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.leftMouseDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.leftMouseUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.leftMouseDragged.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.rightMouseDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.rightMouseUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.rightMouseDragged.rawValue))

        let running = EventTapHub.shared.register(
            channel: .pointer,
            id: hubID,
            priority: 40,
            eventMask: mask,
            passesSyntheticEvents: false,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(running)
            },
            onTapDisabled: { [weak self] in
                self?.cancelActiveGesture()
            },
            handler: { [weak self] type, event in
                self?.handleEvent(type: type, event: event) ?? .passThrough
            }
        )

        guard running else {
            EventTapHub.shared.unregister(channel: .pointer, id: hubID)
            isRunning = false
            return false
        }

        isRunning = true
        return true
    }

    public func stop() {
        cancelActiveGesture()
        EventTapHub.shared.unregister(channel: .pointer, id: hubID)
        isRunning = false
    }

    /// Called by `EventTapHub` when the shared pointer tap is created, lost, or recovered.
    private func hubTapRunningChanged(_ running: Bool) {
        if running {
            isRunning = true
            return
        }
        guard isRunning else { return }
        cancelActiveGesture()
        isRunning = false
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> EventTapHub.Disposition {
        guard configuration.isEnabled else {
            return .passThrough
        }

        let location = event.location
        let pointer = WindowPoint(x: Double(location.x), y: Double(location.y))
        let modifiers = Self.modifiers(from: event.flags)

        switch type {
        case .leftMouseDown:
            if case .modifierResize(_, .right, _, _, _, _) = activeGesture {
                return .passThrough
            }
            if configuration.modifierResizeEnabled, isLeftResizeChord(modifiers) {
                if beginModifierResize(at: location, pointer: pointer, button: .left) {
                    return .consume
                }
            } else if configuration.modifierMoveEnabled, modifiers == configuration.dragModifierPreset.modifiers {
                if beginModifierMove(at: location, pointer: pointer) {
                    return .consume
                }
            } else if configuration.dragToEdgeEnabled, modifiers.isEmpty {
                cancelActiveGesture()
                activeGesture = .pendingWindowDrag(startPointer: pointer)
                lastEdgeCheckUptime = 0
                let controller = windowController
                pressBoundsTask = Task.detached(priority: .userInitiated) {
                    controller.windowBounds(at: location)
                }
            }
            return .passThrough

        case .rightMouseDown:
            if case .modifierMove = activeGesture {
                return .passThrough
            }
            if case .modifierResize(_, .left, _, _, _, _) = activeGesture {
                return .passThrough
            }
            if configuration.modifierResizeEnabled, isRightResizeChord(modifiers) {
                if beginModifierResize(at: location, pointer: pointer, button: .right) {
                    return .consume
                }
            }
            return .passThrough

        case .leftMouseDragged:
            switch activeGesture {
            case .modifierMove(let window, let initialPointer, let initialFrame):
                let dx = pointer.x - initialPointer.x
                let dy = pointer.y - initialPointer.y
                enqueueOrigin(
                    WindowPoint(x: initialFrame.x + dx, y: initialFrame.y + dy),
                    on: window
                )
                return .consume

            case .modifierResize(let window, .left, let anchor, let initialPointer, let initialFrame, _):
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: false
                )
                return .consume

            case .modifierResize(_, .right, _, _, _, _):
                return .passThrough

            case .pendingWindowDrag(let startPointer):
                if abs(pointer.x - startPointer.x) > 4 || abs(pointer.y - startPointer.y) > 4 {
                    resolveWindowForDrag()
                }
                return .passThrough

            case .watchingWindowDrag:
                updateWindowDragEdgeSnap(pointer: pointer)
                return .passThrough

            case nil:
                return .passThrough
            }

        case .rightMouseDragged:
            if case .modifierResize(let window, .right, let anchor, let initialPointer, let initialFrame, _) = activeGesture {
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: false
                )
                return .consume
            }
            return .passThrough

        case .leftMouseUp:
            switch activeGesture {
            case .modifierMove:
                endGesture()
                return .consume

            case .modifierResize(let window, .left, let anchor, let initialPointer, let initialFrame, let enhancedUIApp):
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: true
                )
                if let enhancedUIApp {
                    enqueueRestoreEnhancedUI(on: enhancedUIApp)
                }
                endGesture()
                return .consume

            case .modifierResize(_, .right, _, _, _, _):
                return .passThrough

            case .pendingWindowDrag:
                endGesture()
                return .passThrough

            case .watchingWindowDrag(let window, let pid, _, let initialFrame, let didMove, _, _, _):
                let restoreFrame = dragRestoreFrame ?? initialFrame
                endGesture()
                onEdgePreviewChanged?(nil, windowController.primaryScreenHeight())
                // Decide from the release point: the last throttled poll may be older than it.
                if didMove,
                   let snap = edgeSnapTarget(pointer: pointer, currentFrame: initialFrame),
                   let zone = snap.zone,
                   let targetRect = snap.rect {
                    // The commit performs several AX calls; run it after the tap callback returns.
                    let windowBox = AXElementBox(element: window)
                    Task { @MainActor [weak self] in
                        self?.onEdgeSnapCommitted?(windowBox.element, pid, zone, restoreFrame, targetRect)
                    }
                }
                return .passThrough

            case nil:
                return .passThrough
            }

        case .rightMouseUp:
            if case .modifierResize(let window, .right, let anchor, let initialPointer, let initialFrame, let enhancedUIApp) = activeGesture {
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: true
                )
                if let enhancedUIApp {
                    enqueueRestoreEnhancedUI(on: enhancedUIApp)
                }
                endGesture()
                return .consume
            }
            return .passThrough

        default:
            return .passThrough
        }
    }

    private func beginModifierMove(at cgPoint: CGPoint, pointer: WindowPoint) -> Bool {
        guard let hit = windowController.windowUnderCursor(at: cgPoint),
              !configuration.isExcluded(bundleIdentifier: hit.bundleID),
              hit.bundleID != Bundle.main.bundleIdentifier,
              !windowController.isFullScreen(hit.window),
              let currentFrame = windowController.frame(of: hit.window)
        else {
            return false
        }
        cancelActiveGesture()
        activeGesture = .modifierMove(window: hit.window, initialPointer: pointer, initialFrame: currentFrame)
        return true
    }

    private func beginModifierResize(at cgPoint: CGPoint, pointer: WindowPoint, button: ResizeButton) -> Bool {
        guard let hit = windowController.windowUnderCursor(at: cgPoint),
              !configuration.isExcluded(bundleIdentifier: hit.bundleID),
              hit.bundleID != Bundle.main.bundleIdentifier,
              !windowController.isFullScreen(hit.window),
              let currentFrame = windowController.frame(of: hit.window)
        else {
            return false
        }
        cancelActiveGesture()
        let anchor = WindowSnapLayoutEngine.resizeAnchor(pointer: pointer, windowFrame: currentFrame)
        let enhancedUIApp = windowController.disableEnhancedUIIfNeeded(for: hit.window)
        lastResizeUpdateUptime = 0
        activeGesture = .modifierResize(
            window: hit.window,
            button: button,
            anchor: anchor,
            initialPointer: pointer,
            initialFrame: currentFrame,
            enhancedUIApp: enhancedUIApp
        )
        return true
    }

    private func applyModifierResize(
        window: AXUIElement,
        anchor: ResizeAnchor,
        initialPointer: WindowPoint,
        initialFrame: WindowRect,
        pointer: WindowPoint,
        force: Bool
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastResizeUpdateUptime) < 0.016 {
            return
        }
        lastResizeUpdateUptime = now

        let dx = pointer.x - initialPointer.x
        let dy = pointer.y - initialPointer.y
        let nextFrame = WindowSnapLayoutEngine.resizedFrame(
            initialFrame: initialFrame,
            anchor: anchor,
            deltaX: dx,
            deltaY: dy
        )
        let windowBox = AXElementBox(element: window)
        let controller = windowController
        if force {
            // Final frame must always land, after any coalesced intermediate frames.
            axWorker.submitBarrier {
                _ = controller.setFrame(nextFrame, on: windowBox.element, manageEnhancedUI: false)
            }
        } else {
            axWorker.submitLatest {
                _ = controller.setFrame(nextFrame, on: windowBox.element, manageEnhancedUI: false)
            }
        }
    }

    /// Coalesced, off-tap origin update for live modifier dragging.
    private func enqueueOrigin(_ origin: WindowPoint, on window: AXUIElement) {
        let windowBox = AXElementBox(element: window)
        let controller = windowController
        axWorker.submitLatest {
            _ = controller.setOrigin(origin, on: windowBox.element)
        }
    }

    /// Restores `AXEnhancedUserInterface` after any queued frame updates have been applied.
    private func enqueueRestoreEnhancedUI(on appElement: AXUIElement) {
        let appBox = AXElementBox(element: appElement)
        let controller = windowController
        axWorker.submitBarrier {
            controller.restoreEnhancedUI(on: appBox.element)
        }
    }

    private func endGesture() {
        gestureGeneration &+= 1
        activeGesture = nil
        dragRestoreFrame = nil
    }

    /// Resolves the dragged window off the event-tap callback (AX IPC can stall on hung apps).
    private func resolveWindowForDrag() {
        let generation = gestureGeneration
        guard resolveInFlightGeneration != generation else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              !frontApp.isTerminated,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier,
              !configuration.isExcluded(bundleIdentifier: frontApp.bundleIdentifier)
        else {
            endGesture()
            return
        }

        resolveInFlightGeneration = generation
        let pid = frontApp.processIdentifier
        let bundleID = frontApp.bundleIdentifier
        let controller = windowController
        let pressBounds = pressBoundsTask
        Task.detached(priority: .userInitiated) { [weak self] in
            var windowBox: AXElementBox?
            var frame: WindowRect?
            var restoreFrame: WindowRect?
            let press = await pressBounds?.value
            if let window = controller.focusedWindow(for: pid),
               !controller.isFullScreen(window),
               let windowFrame = controller.frame(of: window) {
                windowBox = AXElementBox(element: window)
                frame = windowFrame
                if let press, AccessibilityWindowController.windowID(for: window) == press.id {
                    restoreFrame = press.frame
                }
            }
            await self?.finishResolveWindowForDrag(
                generation: generation,
                pid: pid,
                bundleID: bundleID,
                window: windowBox,
                initialFrame: frame,
                restoreFrame: restoreFrame
            )
        }
    }

    private func finishResolveWindowForDrag(
        generation: UInt64,
        pid: pid_t,
        bundleID: String?,
        window: AXElementBox?,
        initialFrame: WindowRect?,
        restoreFrame: WindowRect?
    ) {
        guard generation == gestureGeneration else { return }
        resolveInFlightGeneration = nil
        guard case .pendingWindowDrag = activeGesture,
              let window,
              let initialFrame
        else {
            endGesture()
            return
        }

        lastEdgeCheckUptime = ProcessInfo.processInfo.systemUptime
        dragRestoreFrame = restoreFrame
        activeGesture = .watchingWindowDrag(
            window: window.element,
            pid: pid,
            bundleID: bundleID,
            initialFrame: initialFrame,
            didMoveWindow: false,
            stationaryChecks: 0,
            activeZone: nil,
            activeTargetRect: nil
        )
    }

    /// Throttled, coalesced edge-snap polling: the AX frame read happens on a background task and
    /// the event-tap callback returns immediately.
    private func updateWindowDragEdgeSnap(pointer: WindowPoint) {
        latestDragPointer = pointer
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastEdgeCheckUptime >= 0.025 else { return }

        let generation = gestureGeneration
        guard pollInFlightGeneration != generation else { return }
        guard case .watchingWindowDrag(let window, _, _, _, _, _, _, _) = activeGesture else {
            return
        }
        lastEdgeCheckUptime = now
        pollInFlightGeneration = generation

        let windowBox = AXElementBox(element: window)
        let controller = windowController
        Task.detached(priority: .userInitiated) { [weak self] in
            let liveFrame = controller.frame(of: windowBox.element)
            await self?.finishWindowDragPoll(generation: generation, liveFrame: liveFrame)
        }
    }

    private func finishWindowDragPoll(generation: UInt64, liveFrame: WindowRect?) {
        guard generation == gestureGeneration else { return }
        pollInFlightGeneration = nil
        let pointer = latestDragPointer

        guard case .watchingWindowDrag(
            let window,
            let pid,
            let bundleID,
            let initialFrame,
            var didMove,
            var stationaryChecks,
            let prevZone,
            _
        ) = activeGesture else {
            return
        }

        guard let liveFrame else {
            cancelActiveGesture()
            return
        }

        if !didMove {
            let movedX = abs(liveFrame.x - initialFrame.x)
            let movedY = abs(liveFrame.y - initialFrame.y)
            let resizedW = abs(liveFrame.width - initialFrame.width)
            let resizedH = abs(liveFrame.height - initialFrame.height)

            if resizedW >= 2 || resizedH >= 2 {
                // User is manually resizing a window border; stop polling for the rest of this drag.
                endGesture()
                return
            }

            // Only activate edge snapping if the window's position moved without a manual border resize.
            if movedX > 4 || movedY > 4 {
                didMove = true
            } else {
                stationaryChecks += 1
                if stationaryChecks >= 3 {
                    // Window hasn't moved across multiple drag checks (likely text selection or canvas drag).
                    endGesture()
                    return
                }
                activeGesture = .watchingWindowDrag(
                    window: window,
                    pid: pid,
                    bundleID: bundleID,
                    initialFrame: initialFrame,
                    didMoveWindow: false,
                    stationaryChecks: stationaryChecks,
                    activeZone: nil,
                    activeTargetRect: nil
                )
                return
            }
        }

        guard let snap = edgeSnapTarget(pointer: pointer, currentFrame: liveFrame) else {
            return
        }
        let zone = snap.zone
        let targetRect = snap.rect

        activeGesture = .watchingWindowDrag(
            window: window,
            pid: pid,
            bundleID: bundleID,
            initialFrame: initialFrame,
            didMoveWindow: didMove,
            stationaryChecks: stationaryChecks,
            activeZone: zone,
            activeTargetRect: targetRect
        )

        if zone != prevZone || targetRect == nil {
            let preview = configuration.showSnapPreviewOverlay ? targetRect : nil
            onEdgePreviewChanged?(preview, windowController.primaryScreenHeight())
        }
    }

    /// Edge zone and target frame for `pointer`; `nil` when it is on no display.
    private func edgeSnapTarget(
        pointer: WindowPoint,
        currentFrame: WindowRect
    ) -> (zone: WindowSnapAction?, rect: WindowRect?)? {
        let displays = windowController.availableDisplays()
        guard let display = WindowSnapLayoutEngine.displayContaining(point: pointer, in: displays) else {
            return nil
        }

        let zone = WindowSnapLayoutEngine.edgeSnapZone(
            cursor: pointer,
            in: display,
            threshold: configuration.edgeSnapThreshold
        )

        var targetRect: WindowRect?
        if let zone {
            targetRect = WindowSnapLayoutEngine.targetFrame(
                for: zone,
                currentFrame: currentFrame,
                display: display,
                allDisplays: displays,
                windowGap: configuration.windowGap,
                screenEdgeGap: configuration.screenEdgeGap
            )
        }
        return (zone: zone, rect: targetRect)
    }

    private func cancelActiveGesture() {
        let previous = activeGesture
        endGesture()

        switch previous {
        case .modifierResize(_, _, _, _, _, let enhancedUIApp):
            if let enhancedUIApp {
                enqueueRestoreEnhancedUI(on: enhancedUIApp)
            }
        case .watchingWindowDrag(_, _, _, _, _, _, let zone, _) where zone != nil:
            onEdgePreviewChanged?(nil, windowController.primaryScreenHeight())
        default:
            break
        }
    }

    private func isRightResizeChord(_ modifiers: GlobalHotkey.Modifiers) -> Bool {
        switch configuration.resizeTrigger {
        case .rightDragWithModifiers, .both:
            return modifiers == configuration.dragModifierPreset.modifiers
        case .leftDragWithShift:
            return false
        }
    }

    private func isLeftResizeChord(_ modifiers: GlobalHotkey.Modifiers) -> Bool {
        switch configuration.resizeTrigger {
        case .leftDragWithShift, .both:
            let base = configuration.dragModifierPreset.modifiers
            guard !base.contains(.shift) else { return false }
            return modifiers == base.union(.shift)
        case .rightDragWithModifiers:
            return false
        }
    }

    private static func modifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.maskCommand)   { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        return result
    }
}
