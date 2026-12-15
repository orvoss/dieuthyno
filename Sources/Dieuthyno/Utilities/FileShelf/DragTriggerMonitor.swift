import AppKit
import Foundation
import DieuthynoCore

enum DragRevealTrigger: Equatable {
    case shake
    case modifier
    case edgeHover
}

/// Monitors active system drag operations to auto-reveal the File Shelf without requiring
/// Accessibility permission.
///
/// Combines `NSPasteboard(name: .drag).changeCount`, global mouse-drag / flags monitors,
/// and a lightweight tracking timer (which keeps gesture detection alive even while Finder's
/// nested Cocoa drag loop swallows global `leftMouseDragged` callbacks).
///
/// Idle cost is zero: ordinary clicks never start the 30 Hz timer. It is armed only by an actual
/// `leftMouseDragged` event, runs for at most `dragProbeWindow` seconds waiting for the drag pasteboard
/// to change (confirming a real drag-and-drop session rather than a text selection or window drag),
/// and then keeps running only for the confirmed session. It always stops on `leftMouseUp`.
@MainActor
final class DragTriggerMonitor {
    var onRevealTriggered: ((NSPoint, DragRevealTrigger) -> Void)?
    var onDragSessionEndedAfterReveal: (() -> Void)?

    /// Set to `true` while a drag session originated from inside the File Shelf itself,
    /// preventing self-drag-out from re-triggering reveal.
    var isInternalDragActive: Bool = false

    private var configuration: FileShelfConfiguration
    private var shakeDetector = DragShakeDetector()

    private var isStarted: Bool = false
    private var isDragSessionActive: Bool = false
    private var hasTriggeredForCurrentDrag: Bool = false
    private var lastDragPasteboardChangeCount: Int = 0
    private var lastShakeSampleTimestamp: TimeInterval = 0
    /// System-uptime deadline for the current mouse-down's pasteboard probe (`0` = not armed yet).
    private var dragProbeDeadline: TimeInterval = 0

    private nonisolated(unsafe) var globalEventMonitor: Any?
    private nonisolated(unsafe) var pollTimer: Timer?

    private static let activeDragPollInterval: TimeInterval = 1.0 / 30.0
    /// Maximum time to poll for a drag-pasteboard change after the first `leftMouseDragged` event.
    private static let dragProbeWindow: TimeInterval = 1.0

    init(configuration: FileShelfConfiguration) {
        self.configuration = configuration
    }

    deinit {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
        }
        pollTimer?.invalidate()
    }

    func updateConfiguration(_ newConfiguration: FileShelfConfiguration) {
        configuration = newConfiguration
        if isStarted && (!configuration.isEnabled || !configuration.hasAnyDragTriggerEnabled) {
            stop()
        }
    }

    func start() {
        guard !isStarted, configuration.isEnabled, configuration.hasAnyDragTriggerEnabled else {
            return
        }
        isStarted = true
        lastDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
        resetDragSession()

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]
        ) { [weak self] event in
            let eventType = event.type
            Task { @MainActor [weak self] in
                self?.handleGlobalEvent(type: eventType)
            }
        }
    }

    func stop() {
        isStarted = false
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        stopTrackingTimer()
        resetDragSession()
    }

    // MARK: - Event Handling

    private func handleGlobalEvent(type: NSEvent.EventType) {
        guard isStarted, configuration.isEnabled else { return }

        switch type {
        case .leftMouseDown:
            guard !isInternalDragActive else { return }
            // Ordinary clicks must stay free: only capture the pasteboard baseline, no timer.
            dragProbeDeadline = 0
            if !isDragSessionActive {
                lastDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
            }

        case .leftMouseUp:
            dragProbeDeadline = 0
            stopTrackingTimer()
            endDragSession()

        case .leftMouseDragged:
            guard !isInternalDragActive else { return }
            sampleDragState(fromTimer: false, armsProbe: true)

        case .flagsChanged:
            guard isDragSessionActive || pollTimer != nil || (NSEvent.pressedMouseButtons & 1) != 0 else {
                return
            }
            sampleDragState(fromTimer: false)

        default:
            break
        }
    }

    private func sampleDragState(fromTimer: Bool, armsProbe: Bool = false) {
        guard isStarted, configuration.isEnabled, configuration.hasAnyDragTriggerEnabled else {
            stopTrackingTimer()
            return
        }

        let leftButtonDown = (NSEvent.pressedMouseButtons & 1) != 0
        if !leftButtonDown {
            dragProbeDeadline = 0
            stopTrackingTimer()
            if isDragSessionActive || hasTriggeredForCurrentDrag {
                endDragSession()
            }
            lastDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
            return
        }

        if isInternalDragActive {
            stopTrackingTimer()
            lastDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
            return
        }

        let dragPasteboardCount = NSPasteboard(name: .drag).changeCount
        if !isDragSessionActive {
            // Confirm an actual drag-and-drop pasteboard payload started rather than a window drag or text selection.
            guard dragPasteboardCount != lastDragPasteboardChangeCount else {
                updateDragProbe(fromTimer: fromTimer, armsProbe: armsProbe)
                return
            }
            lastDragPasteboardChangeCount = dragPasteboardCount
            beginDragSession()
        }

        guard isDragSessionActive, !hasTriggeredForCurrentDrag else { return }

        let cursor = NSEvent.mouseLocation
        let flags = NSEvent.modifierFlags

        if let trigger = evaluateTriggers(cursor: cursor, modifierFlags: flags, fromTimer: fromTimer) {
            hasTriggeredForCurrentDrag = true
            onRevealTriggered?(cursor, trigger)
        }
    }

    /// Bounded pasteboard probe: the first real drag event arms the timer for `dragProbeWindow`
    /// seconds; if the drag pasteboard never changes (text selection, window drag, canvas drag) the
    /// timer stops itself and stays off until the next mouse-down.
    private func updateDragProbe(fromTimer: Bool, armsProbe: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if fromTimer {
            if now >= dragProbeDeadline {
                stopTrackingTimer()
            }
            return
        }
        guard armsProbe else { return }
        if dragProbeDeadline == 0 {
            dragProbeDeadline = now + Self.dragProbeWindow
        }
        if now < dragProbeDeadline {
            startTrackingTimer()
        }
    }

    private func beginDragSession() {
        dragProbeDeadline = 0
        isDragSessionActive = true
        hasTriggeredForCurrentDrag = false
        lastShakeSampleTimestamp = 0
        shakeDetector.reset(preserveCooldown: true)
        startTrackingTimer()
    }

    private func endDragSession() {
        stopTrackingTimer()
        guard isDragSessionActive || hasTriggeredForCurrentDrag else { return }
        let hadTriggered = hasTriggeredForCurrentDrag
        resetDragSession()
        if hadTriggered {
            onDragSessionEndedAfterReveal?()
        }
    }

    private func resetDragSession() {
        isDragSessionActive = false
        hasTriggeredForCurrentDrag = false
        lastShakeSampleTimestamp = 0
        shakeDetector.reset(preserveCooldown: false)
    }

    private func startTrackingTimer() {
        guard isStarted, pollTimer == nil else { return }
        let timer = Timer(timeInterval: Self.activeDragPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleDragState(fromTimer: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopTrackingTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Trigger Evaluation

    private func evaluateTriggers(
        cursor: NSPoint,
        modifierFlags: NSEvent.ModifierFlags,
        fromTimer: Bool
    ) -> DragRevealTrigger? {
        if configuration.revealOnModifierDuringDrag,
           Self.matchesModifier(configuration.dragRevealModifier, flags: modifierFlags)
        {
            return .modifier
        }

        if configuration.revealOnEdgeHoverDuringDrag,
           isCursorNearTriggerEdge(cursor)
        {
            return .edgeHover
        }

        if configuration.revealOnShakeDuringDrag {
            let now = ProcessInfo.processInfo.systemUptime
            let recentlySampled = fromTimer && (now - lastShakeSampleTimestamp < Self.activeDragPollInterval * 0.5)
            if !recentlySampled && now > lastShakeSampleTimestamp {
                lastShakeSampleTimestamp = now
                if shakeDetector.record(x: Double(cursor.x), y: Double(cursor.y), timestamp: now) {
                    return .shake
                }
            }
        }

        return nil
    }

    private func isCursorNearTriggerEdge(_ cursor: NSPoint) -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }

        let point = ShelfPoint(x: Double(cursor.x), y: Double(cursor.y))
        let screenRects = screens.map {
            ShelfRect(
                x: Double($0.frame.origin.x),
                y: Double($0.frame.origin.y),
                width: Double($0.frame.size.width),
                height: Double($0.frame.size.height)
            )
        }

        let targetIndex: Int
        switch configuration.displayFollowMode {
        case .followCursor:
            targetIndex = ShelfPlacementCalculator.screenIndex(for: point, in: screenRects) ?? 0
        case .primaryDisplay:
            targetIndex = 0
        }

        return ShelfPlacementCalculator.isPointNearEdge(
            point,
            edge: configuration.preferredEdge,
            in: screenRects[targetIndex],
            threshold: configuration.edgeHoverThresholdPoints
        )
    }

    private static func matchesModifier(
        _ modifier: ShelfDragModifier,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        switch modifier {
        case .option:
            return flags.contains(.option)
        case .command:
            return flags.contains(.command)
        case .shift:
            return flags.contains(.shift)
        case .control:
            return flags.contains(.control)
        }
    }
}
