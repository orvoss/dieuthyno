import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore

/// Manages low-overhead `EventTapHub` pointer registrations and a display-synced smooth-scroll loop for Mouse Fix.
///
/// Energy-efficient registration design (all on the shared `.pointer` channel, priority `30`):
/// 1. `mouseFix.scroll` listens only to `.scrollWheel` — registered only when scrolling features are active.
/// 2. `mouseFix.buttons` listens only to `.otherMouseDown` / `.otherMouseUp` / `.otherMouseDragged` —
///    registered only when button remapping or drag-to-scroll is active (zero wakeups on left/right
///    clicks or cursor movement). Drag events are gated in the handler to the window where an
///    intercepted button is held, so the shared Mach port is never rebuilt on every button press.
/// 3. Disabled features are unregistered entirely, so they incur zero overhead.
/// 4. Smooth-scroll timer runs at the active display's refresh rate (60Hz / 120Hz ProMotion) ONLY
///    while `SmoothScrollEngine.isAnimating` is true, cancelling itself immediately at rest.
///
/// Must be created, configured, started, and stopped on the main thread.
@MainActor
public final class MouseFixEventTap {
    /// Holds workspace observer tokens and temporary event monitors so the nonisolated `deinit`
    /// can hand them to the main actor.
    private final class ObserverBox: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []
        var doubleClickMoveMonitor: Any?
    }

    private static let priority = 30

    /// Stable `EventTapHub` registration identifiers (unique per instance).
    private nonisolated let scrollHubID = "mouseFix.scroll.\(UUID().uuidString)"
    private nonisolated let buttonHubID = "mouseFix.buttons.\(UUID().uuidString)"
    private nonisolated let observerBox = ObserverBox()

    private var isStarted = false
    private var isScrollTapEnabled = false
    private var isButtonTapEnabled = false
    private var isDragTapEnabled = false

    private var scrollEngine = SmoothScrollEngine()
    private var buttonMachine = MouseButtonGestureStateMachine()
    private let dispatcher = MouseActionDispatcher()
    private lazy var syntheticEventSource: CGEventSource? = CGEventSource(stateID: .hidSystemState)

    private nonisolated(unsafe) var animationTimer: DispatchSourceTimer?
    private var lastAnimationTickUptime: TimeInterval = 0
    private nonisolated(unsafe) var holdTimerWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var doubleClickTimerWorkItem: DispatchWorkItem?

    private var frontmostBundleIdentifier: String?
    private var activeButtonBundleIdentifier: String?
    private var activeButtonFlags: CGEventFlags = []
    private var activeScrollBundleIdentifier: String?
    private var lastScrollBundleLookupUptime: TimeInterval = 0

    public var configuration: MouseFixConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            if !configuration.isEnabled {
                resetAllState()
            }
            if isRunning {
                reconcileTapEnableStates()
            }
        }
    }

    public var onSmoothedScrollStarted: (() -> Void)?
    public var onActionTriggered: ((MouseAction) -> Void)?
    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    public init(configuration: MouseFixConfiguration) {
        self.configuration = configuration
        self.frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        installWorkspaceObservers()
    }

    deinit {
        animationTimer?.cancel()
        holdTimerWorkItem?.cancel()
        doubleClickTimerWorkItem?.cancel()
        // `EventTapHub` / `NSWorkspace` are main-actor isolated; hop with Sendable copies only.
        let scrollID = scrollHubID
        let buttonID = buttonHubID
        let box = observerBox
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .pointer, id: scrollID)
            EventTapHub.shared.unregister(channel: .pointer, id: buttonID)
            for token in box.tokens {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
            }
            box.tokens.removeAll()
            if let monitor = box.doubleClickMoveMonitor {
                NSEvent.removeMonitor(monitor)
                box.doubleClickMoveMonitor = nil
            }
        }
    }

    @discardableResult
    public func start() -> Bool {
        assert(Thread.isMainThread, "MouseFixEventTap.start() must be called on the main thread.")
        if isRunning {
            reconcileTapEnableStates()
            return isRunning
        }

        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        resetAllState()

        isStarted = true
        isScrollTapEnabled = false
        isButtonTapEnabled = false
        isDragTapEnabled = false

        isRunning = true
        reconcileTapEnableStates()
        return isRunning
    }

    public func stop() {
        isStarted = false

        EventTapHub.shared.unregister(channel: .pointer, id: buttonHubID)
        EventTapHub.shared.unregister(channel: .pointer, id: scrollHubID)

        isScrollTapEnabled = false
        isButtonTapEnabled = false
        isDragTapEnabled = false

        resetAllState()

        isRunning = false
    }

    // MARK: - State & Tap Lifecycle

    private func resetAllState() {
        stopAnimationTimer()
        cancelHoldTimer()
        cancelDoubleClickTimer()
        removeDoubleClickMoveMonitor()
        scrollEngine.reset()
        buttonMachine.reset()
        activeButtonBundleIdentifier = nil
        activeButtonFlags = []
        activeScrollBundleIdentifier = nil
        lastScrollBundleLookupUptime = 0
        setDragTapEnabled(false)
    }

    private func reconcileTapEnableStates() {
        guard isStarted else { return }
        let scrollOK = setScrollTapEnabled(configuration.needsScrollTap)
        let buttonOK = setButtonTapEnabled(configuration.needsButtonTap)
        setDragTapEnabled(configuration.needsButtonTap && buttonMachine.needsActiveDragMonitoring)

        if !(scrollOK && buttonOK) {
            // The shared tap could not be created (e.g. Accessibility revoked): drop to a clean stopped state.
            stop()
        }
    }

    /// Registers or unregisters the scroll handler. Returns `false` only if registration failed.
    @discardableResult
    private func setScrollTapEnabled(_ enabled: Bool) -> Bool {
        guard enabled != isScrollTapEnabled else { return true }
        isScrollTapEnabled = enabled
        if enabled {
            let running = EventTapHub.shared.register(
                channel: .pointer,
                id: scrollHubID,
                priority: Self.priority,
                eventMask: CGEventMask(1) << UInt64(CGEventType.scrollWheel.rawValue),
                passesSyntheticEvents: false,
                onTapRunningChanged: { [weak self] running in
                    self?.hubTapRunningChanged(running)
                },
                onTapDisabled: { [weak self] in
                    self?.resetAllState()
                },
                handler: { [weak self] type, event in
                    self?.handleScrollEvent(type: type, event: event) ?? .passThrough
                }
            )
            if !running {
                EventTapHub.shared.unregister(channel: .pointer, id: scrollHubID)
                isScrollTapEnabled = false
                return false
            }
        } else {
            EventTapHub.shared.unregister(channel: .pointer, id: scrollHubID)
            stopAnimationTimer()
            scrollEngine.reset()
        }
        return true
    }

    /// Registers or unregisters the button + drag handler. Returns `false` only if registration failed.
    @discardableResult
    private func setButtonTapEnabled(_ enabled: Bool) -> Bool {
        guard enabled != isButtonTapEnabled else { return true }
        isButtonTapEnabled = enabled
        if enabled {
            let buttonMask: CGEventMask =
                (CGEventMask(1) << UInt64(CGEventType.otherMouseDown.rawValue)) |
                (CGEventMask(1) << UInt64(CGEventType.otherMouseUp.rawValue)) |
                (CGEventMask(1) << UInt64(CGEventType.otherMouseDragged.rawValue))
            let running = EventTapHub.shared.register(
                channel: .pointer,
                id: buttonHubID,
                priority: Self.priority,
                eventMask: buttonMask,
                passesSyntheticEvents: false,
                onTapRunningChanged: { [weak self] running in
                    self?.hubTapRunningChanged(running)
                },
                onTapDisabled: { [weak self] in
                    self?.resetAllState()
                },
                handler: { [weak self] type, event in
                    self?.handleButtonEvent(type: type, event: event) ?? .passThrough
                }
            )
            if !running {
                EventTapHub.shared.unregister(channel: .pointer, id: buttonHubID)
                isButtonTapEnabled = false
                return false
            }
        } else {
            EventTapHub.shared.unregister(channel: .pointer, id: buttonHubID)
            cancelHoldTimer()
            cancelDoubleClickTimer()
            removeDoubleClickMoveMonitor()
            buttonMachine.reset()
            setDragTapEnabled(false)
        }
        return true
    }

    /// Gates `otherMouseDragged` handling to the window where an intercepted button is held. The drag
    /// events share the `mouseFix.buttons` registration so toggling this never rebuilds the Mach port.
    private func setDragTapEnabled(_ enabled: Bool) {
        guard enabled != isDragTapEnabled else { return }
        isDragTapEnabled = enabled
    }

    /// Called by `EventTapHub` when the shared pointer tap is created, lost, or recovered.
    private func hubTapRunningChanged(_ running: Bool) {
        guard isStarted else { return }
        if running {
            isRunning = true
            return
        }
        guard isRunning else { return }
        resetAllState()
        isRunning = false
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
                self?.activeScrollBundleIdentifier = nil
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
        resetAllState()
        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        guard isRunning else { return }

        // `EventTapHub` re-enables the shared tap on `.tapDisabledBy*`; only rebuild if the channel died.
        if (isScrollTapEnabled || isButtonTapEnabled) && !EventTapHub.shared.isChannelRunning(.pointer) {
            stop()
            _ = start()
        }
    }

    // MARK: - Scroll Handling

    private func handleScrollEvent(
        type: CGEventType,
        event: CGEvent
    ) -> EventTapHub.Disposition {
        guard isScrollTapEnabled, configuration.needsScrollTap, type == .scrollWheel else {
            return .passThrough
        }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)

        // Fast bypass for trackpad / Magic Mouse when discrete-only is enabled (zero window lookups).
        if configuration.onlyAffectDiscreteMice && (isContinuous || scrollPhase != 0 || momentumPhase != 0) {
            return .passThrough
        }

        let lineDeltaY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let lineDeltaX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let deltaY = lineDeltaY != 0 ? lineDeltaY : Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) / 10.0
        let deltaX = lineDeltaX != 0 ? lineDeltaX : Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)) / 10.0

        let targetBundle = resolveScrollTargetBundle(at: event.location)
        let wasAnimating = scrollEngine.isAnimating

        let input = ScrollWheelInput(
            deltaY: deltaY,
            deltaX: deltaX,
            isContinuous: isContinuous,
            scrollPhase: scrollPhase,
            momentumPhase: momentumPhase,
            modifiers: Self.mouseModifierFlags(from: event.flags),
            timestamp: ProcessInfo.processInfo.systemUptime
        )

        let decision = scrollEngine.ingest(
            input,
            configuration: configuration,
            frontmostBundleIdentifier: targetBundle
        )

        switch decision {
        case .passThrough:
            return .passThrough

        case .emitImmediate(let outY, let outX, let stripModifiers):
            postLineScroll(deltaY: outY, deltaX: outX, flags: event.flags, stripModifiers: stripModifiers)
            if !wasAnimating {
                Task { @MainActor [weak self] in
                    self?.onSmoothedScrollStarted?()
                }
            }
            return .consume

        case .animateSmoothly:
            if !wasAnimating {
                Task { @MainActor [weak self] in
                    self?.onSmoothedScrollStarted?()
                }
            }
            startAnimationTimerIfNeeded()
            return .consume

        case .emitZoom(let steps):
            dispatcher.postZoom(steps: steps)
            return .consume
        }
    }

    private func startAnimationTimerIfNeeded() {
        guard animationTimer == nil else { return }

        let refreshRate = Self.activeScreenRefreshRate()
        let intervalNanoseconds = UInt64(1_000_000_000 / refreshRate)
        lastAnimationTickUptime = ProcessInfo.processInfo.systemUptime

        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(Int(intervalNanoseconds)),
            leeway: .milliseconds(1)
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.stepSmoothScrollAnimation()
            }
        }
        animationTimer = timer
        timer.resume()
    }

    private static func activeScreenRefreshRate() -> Int {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return max(60, min(240, screen?.maximumFramesPerSecond ?? 60))
    }

    private func stopAnimationTimer() {
        if let timer = animationTimer {
            timer.cancel()
            animationTimer = nil
        }
    }

    private func stepSmoothScrollAnimation() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastAnimationTickUptime
        lastAnimationTickUptime = now

        guard let frame = scrollEngine.advance(dt: dt, configuration: configuration) else {
            stopAnimationTimer()
            return
        }

        postSmoothScrollFrame(frame)

        if !scrollEngine.isAnimating {
            stopAnimationTimer()
        }
    }

    private func postSmoothScrollFrame(_ frame: SmoothScrollFrame) {
        // Avoid spamming empty zero-delta `.changed` frames; always deliver `.began` and `.ended`.
        if frame.phase == .changed && frame.pixelDeltaY == 0 && frame.pixelDeltaX == 0 {
            return
        }

        let source = syntheticEventSource ?? CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: frame.pixelDeltaY,
            wheel2: frame.pixelDeltaX,
            wheel3: 0
        ) else {
            return
        }

        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        switch frame.phase {
        case .none:
            break
        case .began:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        case .changed:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        case .ended:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        }

        if !frame.stripModifiers.isEmpty {
            event.flags = event.flags.subtracting(Self.cgEventFlags(from: frame.stripModifiers))
        }
        event.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        event.post(tap: .cgSessionEventTap)
    }

    private func postLineScroll(
        deltaY: Int32,
        deltaX: Int32,
        flags: CGEventFlags,
        stripModifiers: MouseModifierFlags
    ) {
        let source = syntheticEventSource ?? CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .line,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) else {
            return
        }

        var outFlags = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        if !stripModifiers.isEmpty {
            outFlags.subtract(Self.cgEventFlags(from: stripModifiers))
        }
        event.flags = outFlags
        event.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        event.post(tap: .cgSessionEventTap)
    }

    // MARK: - Button & Gesture Handling

    private func handleButtonEvent(
        type: CGEventType,
        event: CGEvent
    ) -> EventTapHub.Disposition {
        if type == .otherMouseDragged {
            return handleDragEvent(event)
        }

        guard isButtonTapEnabled, configuration.needsButtonTap else {
            return .passThrough
        }

        let rawButton = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        guard let button = MouseButton(rawValue: rawButton) else {
            return .passThrough
        }

        let loc = event.location
        let point = PointerPoint(x: Double(loc.x), y: Double(loc.y))
        let timestamp = ProcessInfo.processInfo.systemUptime

        switch type {
        case .otherMouseDown:
            // Do not disturb in-flight button state or overwrite active button metadata if another
            // extra button is pressed simultaneously.
            if buttonMachine.hasActivePress {
                return .passThrough
            }

            activeButtonFlags = event.flags
            let targetBundle: String?
            if configuration.excludedBundleIdentifiers.isEmpty {
                targetBundle = nil
            } else {
                targetBundle = Self.bundleIdentifierUnderCursor(at: loc)
                    ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    ?? frontmostBundleIdentifier
            }
            activeButtonBundleIdentifier = targetBundle

            let decision = buttonMachine.process(
                event: .buttonDown(button: button, location: point, timestamp: timestamp),
                configuration: configuration,
                frontmostBundleIdentifier: targetBundle
            )
            setDragTapEnabled(buttonMachine.needsActiveDragMonitoring)
            updateDoubleClickMoveMonitor()
            return apply(buttonDecision: decision, originalEvent: event)

        case .otherMouseUp:
            let targetBundle = activeButtonBundleIdentifier
            let decision = buttonMachine.process(
                event: .buttonUp(button: button, location: point, timestamp: timestamp),
                configuration: configuration,
                frontmostBundleIdentifier: targetBundle
            )
            setDragTapEnabled(buttonMachine.needsActiveDragMonitoring)
            updateDoubleClickMoveMonitor()
            if buttonMachine.phase == .idle {
                activeButtonBundleIdentifier = nil
            }
            return apply(buttonDecision: decision, originalEvent: event)

        default:
            return .passThrough
        }
    }

    private func handleDragEvent(_ event: CGEvent) -> EventTapHub.Disposition {
        guard isDragTapEnabled, buttonMachine.needsActiveDragMonitoring else {
            return .passThrough
        }

        let rawButton = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        guard let button = MouseButton(rawValue: rawButton) else {
            return .passThrough
        }

        let loc = event.location
        let point = PointerPoint(x: Double(loc.x), y: Double(loc.y))
        let timestamp = ProcessInfo.processInfo.systemUptime

        let decision = buttonMachine.process(
            event: .buttonDragged(button: button, location: point, timestamp: timestamp),
            configuration: configuration,
            frontmostBundleIdentifier: activeButtonBundleIdentifier
        )
        setDragTapEnabled(buttonMachine.needsActiveDragMonitoring)
        updateDoubleClickMoveMonitor()
        return apply(buttonDecision: decision, originalEvent: event)
    }

    private func apply(
        buttonDecision decision: MouseButtonDecision,
        originalEvent event: CGEvent?
    ) -> EventTapHub.Disposition {
        if decision.cancelHoldTimer {
            cancelHoldTimer()
        }
        if decision.cancelDoubleClickTimer {
            cancelDoubleClickTimer()
        }

        if let holdSchedule = decision.scheduleHoldTimer {
            scheduleHoldTimer(
                button: holdSchedule.button,
                token: holdSchedule.token,
                delayMs: holdSchedule.delayMs
            )
        }

        if let dblSchedule = decision.scheduleDoubleClickTimer {
            scheduleDoubleClickTimer(
                button: dblSchedule.button,
                token: dblSchedule.token,
                delayMs: dblSchedule.delayMs
            )
        }

        if let dragDelta = decision.dragScrollDelta {
            let frame = scrollEngine.ingestDragScroll(
                deltaX: dragDelta.deltaX,
                deltaY: dragDelta.deltaY,
                dt: dragDelta.dt,
                configuration: configuration
            )
            postSmoothScrollFrame(frame)
        }

        if decision.endDragScroll {
            scrollEngine.endDragScroll(
                configuration: configuration,
                pointerWasStationary: decision.dragScrollWasStationary
            )
            if scrollEngine.isAnimating {
                startAnimationTimerIfNeeded()
            }
        }

        if let preceding = decision.precedingAction {
            let point = CGPoint(x: preceding.location.x, y: preceding.location.y)
            dispatcher.perform(preceding.action, at: point, flags: activeButtonFlags)
            Task { @MainActor [weak self] in
                self?.onActionTriggered?(preceding.action)
            }
        }

        if let action = decision.performAction {
            let point = event?.location ?? NSEvent.mouseLocationInQuartzCoordinates
            let flags = event?.flags ?? activeButtonFlags
            dispatcher.perform(action, at: point, flags: flags)
            Task { @MainActor [weak self] in
                self?.onActionTriggered?(action)
            }
        }

        if let replay = decision.replayButtonClick {
            let point = CGPoint(x: replay.location.x, y: replay.location.y)
            dispatcher.replayOtherMouseClick(button: replay.button, at: point, flags: activeButtonFlags)
        }

        guard event != nil else { return .consume }
        return decision.consumeOriginalEvent ? .consume : .passThrough
    }

    // MARK: - Single-Shot Timers

    private func scheduleHoldTimer(button: MouseButton, token: UInt64, delayMs: Double) {
        cancelHoldTimer()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.holdTimerWorkItem = nil
                let decision = self.buttonMachine.process(
                    event: .holdTimerFired(button: button, token: token),
                    configuration: self.configuration,
                    frontmostBundleIdentifier: self.activeButtonBundleIdentifier
                )
                self.setDragTapEnabled(self.buttonMachine.needsActiveDragMonitoring)
                self.updateDoubleClickMoveMonitor()
                _ = self.apply(buttonDecision: decision, originalEvent: nil)
            }
        }
        holdTimerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs.rounded())), execute: work)
    }

    private func cancelHoldTimer() {
        holdTimerWorkItem?.cancel()
        holdTimerWorkItem = nil
    }

    private func scheduleDoubleClickTimer(button: MouseButton, token: UInt64, delayMs: Double) {
        cancelDoubleClickTimer()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.doubleClickTimerWorkItem = nil
                let decision = self.buttonMachine.process(
                    event: .doubleClickTimerFired(button: button, token: token),
                    configuration: self.configuration,
                    frontmostBundleIdentifier: self.activeButtonBundleIdentifier
                )
                self.setDragTapEnabled(self.buttonMachine.needsActiveDragMonitoring)
                self.updateDoubleClickMoveMonitor()
                if self.buttonMachine.phase == .idle {
                    self.activeButtonBundleIdentifier = nil
                }
                _ = self.apply(buttonDecision: decision, originalEvent: nil)
            }
        }
        doubleClickTimerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs.rounded())), execute: work)
    }

    private func cancelDoubleClickTimer() {
        doubleClickTimerWorkItem?.cancel()
        doubleClickTimerWorkItem = nil
    }

    private func updateDoubleClickMoveMonitor() {
        let shouldMonitor = isButtonTapEnabled && buttonMachine.isAwaitingSecondClick
        if shouldMonitor {
            guard observerBox.doubleClickMoveMonitor == nil else { return }
            observerBox.doubleClickMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleDoubleClickWindowPointerMove()
                }
            }
        } else {
            removeDoubleClickMoveMonitor()
        }
    }

    private func removeDoubleClickMoveMonitor() {
        if let monitor = observerBox.doubleClickMoveMonitor {
            NSEvent.removeMonitor(monitor)
            observerBox.doubleClickMoveMonitor = nil
        }
    }

    private func handleDoubleClickWindowPointerMove() {
        guard isButtonTapEnabled, buttonMachine.isAwaitingSecondClick else {
            removeDoubleClickMoveMonitor()
            return
        }

        let loc = CGEvent(source: nil)?.location ?? NSEvent.mouseLocationInQuartzCoordinates
        let point = PointerPoint(x: Double(loc.x), y: Double(loc.y))
        let decision = buttonMachine.process(
            event: .pointerMoved(location: point),
            configuration: configuration,
            frontmostBundleIdentifier: activeButtonBundleIdentifier
        )
        setDragTapEnabled(buttonMachine.needsActiveDragMonitoring)
        updateDoubleClickMoveMonitor()
        if buttonMachine.phase == .idle {
            activeButtonBundleIdentifier = nil
        }
        _ = apply(buttonDecision: decision, originalEvent: nil)
    }

    // MARK: - Helpers

    private func resolveScrollTargetBundle(at point: CGPoint) -> String? {
        guard !configuration.excludedBundleIdentifiers.isEmpty else {
            return nil
        }

        // Throttle WindowServer window-list IPC during rapid wheel spins (cache for 350ms).
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = activeScrollBundleIdentifier, now - lastScrollBundleLookupUptime < 0.35 {
            return cached
        }

        lastScrollBundleLookupUptime = now
        let resolved = Self.bundleIdentifierUnderCursor(at: point)
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ?? frontmostBundleIdentifier
        activeScrollBundleIdentifier = resolved
        return resolved
    }

    private nonisolated static func mouseModifierFlags(from flags: CGEventFlags) -> MouseModifierFlags {
        var result: MouseModifierFlags = []
        if flags.contains(.maskShift)     { result.insert(.shift) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand)   { result.insert(.command) }
        return result
    }

    private static func cgEventFlags(from modifiers: MouseModifierFlags) -> CGEventFlags {
        var result: CGEventFlags = []
        if modifiers.contains(.shift)   { result.insert(.maskShift) }
        if modifiers.contains(.control) { result.insert(.maskControl) }
        if modifiers.contains(.option)  { result.insert(.maskAlternate) }
        if modifiers.contains(.command) { result.insert(.maskCommand) }
        return result
    }

    private static func bundleIdentifierUnderCursor(at point: CGPoint) -> String? {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        for windowInfo in infoList {
            guard let pidNumber = windowInfo[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let pid = pid_t(pidNumber.int32Value)
            if pid == ownPID { continue }

            if let alpha = windowInfo[kCGWindowAlpha as String] as? Double, alpha <= 0 {
                continue
            }
            if let layer = windowInfo[kCGWindowLayer as String] as? Int, layer < 0 {
                continue
            }

            guard let boundsDict = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  !bounds.isEmpty,
                  bounds.contains(point)
            else {
                continue
            }

            if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                return bundleID
            }
        }

        return nil
    }
}

private extension NSEvent {
    /// Current cursor location converted from AppKit bottom-left coordinates into Quartz top-left coordinates.
    static var mouseLocationInQuartzCoordinates: CGPoint {
        let loc = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: loc.x, y: primaryHeight - loc.y)
    }
}
