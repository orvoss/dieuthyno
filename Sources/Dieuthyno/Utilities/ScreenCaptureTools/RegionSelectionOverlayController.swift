import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Display-local selection returned by `RegionSelectionOverlayController`.
public struct ScreenRegionSelection: Sendable, Equatable {
    /// Selected rectangle in display-local points with a top-left origin (matching `SCStreamConfiguration.sourceRect`).
    public let rect: CGRect
    public let displayID: CGDirectDisplayID
    public let backingScaleFactor: CGFloat

    public init(rect: CGRect, displayID: CGDirectDisplayID, backingScaleFactor: CGFloat) {
        self.rect = rect
        self.displayID = displayID
        self.backingScaleFactor = backingScaleFactor
    }
}

/// Presents translucent borderless overlay windows across all connected displays
/// so the user can drag a capture rectangle on any monitor, then closes every overlay
/// cleanly and restores the previously frontmost app before delivering the selected region.
@MainActor
public final class RegionSelectionOverlayController {
    private static let minimumSelectionPoints: CGFloat = 6

    /// `true` while any `RegionSelectionOverlayController` has an interactive capture overlay on screen.
    public private(set) static var isAnySelectionActive: Bool = false

    public private(set) var isSelecting: Bool = false {
        didSet {
            Self.isAnySelectionActive = isSelecting
        }
    }

    private var overlayWindows: [RegionOverlayWindow] = []
    private var completionHandler: (@MainActor (ScreenRegionSelection?) -> Void)?
    private var previousFrontmostApp: NSRunningApplication?
    private var didPushCrosshairCursor: Bool = false
    private nonisolated(unsafe) var localEventMonitor: Any?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?
    private nonisolated(unsafe) var deliveryTask: Task<Void, Never>?

    public init() {}

    deinit {
        deliveryTask?.cancel()
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
    }

    public func beginSelection(completion: @escaping @MainActor (ScreenRegionSelection?) -> Void) {
        if isSelecting {
            cancel()
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = frontmost
        } else {
            previousFrontmostApp = nil
        }

        isSelecting = true
        completionHandler = completion

        let mouseLocation = NSEvent.mouseLocation
        var keyCandidate: RegionOverlayWindow?
        let cursorScreen = screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main ?? screens.first

        for screen in screens {
            guard let displayID = Self.displayID(for: screen) else { continue }
            let window = RegionOverlayWindow(screen: screen)
            window.onCancel = { [weak self] in
                self?.cancel()
            }

            let topBarInset = max(
                screen.safeAreaInsets.top,
                screen.frame.maxY - screen.visibleFrame.maxY,
                NSStatusBar.system.thickness
            )
            let canvas = RegionSelectionCanvasView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                displayID: displayID,
                backingScaleFactor: max(screen.backingScaleFactor, 1.0),
                topBarInset: topBarInset,
                showInitialHint: screen === cursorScreen
            )
            canvas.onComplete = { [weak self] selection in
                self?.finish(with: selection)
            }
            canvas.onCancel = { [weak self] in
                self?.cancel()
            }

            window.contentView = canvas
            window.orderFrontRegardless()
            overlayWindows.append(window)

            if screen === cursorScreen {
                keyCandidate = window
            }
        }

        guard !overlayWindows.isEmpty else {
            previousFrontmostApp = nil
            isSelecting = false
            let pending = completionHandler
            completionHandler = nil
            pending?(nil)
            return
        }

        NSCursor.crosshair.push()
        didPushCrosshairCursor = true

        installLocalEventMonitor()

        NSApp.activate(ignoringOtherApps: true)
        (keyCandidate ?? overlayWindows.first)?.makeKeyAndOrderFront(nil)

        installResignActiveObserver()
    }

    public func cancel() {
        deliveryTask?.cancel()
        deliveryTask = nil
        tearDownOverlays()

        guard isSelecting else { return }
        isSelecting = false
        let pending = completionHandler
        completionHandler = nil
        pending?(nil)
    }

    // MARK: - Private

    private func finish(with selection: ScreenRegionSelection?) {
        guard let selection,
              selection.rect.width >= Self.minimumSelectionPoints,
              selection.rect.height >= Self.minimumSelectionPoints
        else {
            cancel()
            return
        }

        // Remove all overlays and restore focus immediately before giving WindowServer a brief frame
        // to composite so the dimming scrim and border are never included in the captured image.
        tearDownOverlays()

        deliveryTask?.cancel()
        deliveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.deliveryTask = nil
            self.isSelecting = false
            let pending = self.completionHandler
            self.completionHandler = nil
            pending?(selection)
        }
    }

    private func installLocalEventMonitor() {
        removeLocalEventMonitor()
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { [weak self] event in
            let isCancelEvent = event.type == .rightMouseDown
                || (event.type == .keyDown && event.keyCode == 53)
            if isCancelEvent {
                MainActor.assumeIsolated {
                    guard let self, self.isSelecting else { return }
                    self.cancel()
                }
                return nil
            }
            return event
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func installResignActiveObserver() {
        removeResignActiveObserver()
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isSelecting else { return }
                self.cancel()
            }
        }
    }

    private func removeResignActiveObserver() {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
    }

    private func tearDownOverlays() {
        removeResignActiveObserver()
        removeLocalEventMonitor()

        if didPushCrosshairCursor {
            NSCursor.pop()
            didPushCrosshairCursor = false
        }

        for window in overlayWindows {
            window.onCancel = nil
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        overlayWindows.removeAll()

        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil
        if let appToRestore, !appToRestore.isTerminated {
            _ = appToRestore.activate()
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }
}

// MARK: - Overlay Window

private final class RegionOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: true)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Prevent AppKit from shifting full-screen overlays down below the menu bar or Dock.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        }
    }
}

// MARK: - Non-Interactive Pill View

private final class OverlayPillView: NSView {
    private let label: NSTextField
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat

    init(
        text: String,
        font: NSFont,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        cornerRadius: CGFloat
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.label = NSTextField(labelWithString: text)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        label.font = font
        label.textColor = .white
        label.alignment = .center
        label.isBezeled = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
        updateText(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func updateText(_ text: String) {
        label.stringValue = text
        label.sizeToFit()
        let textSize = label.frame.size
        let pillSize = NSSize(
            width: ceil(textSize.width + horizontalPadding * 2),
            height: ceil(textSize.height + verticalPadding * 2)
        )
        frame.size = pillSize
        label.frame = NSRect(
            x: horizontalPadding,
            y: verticalPadding,
            width: ceil(textSize.width),
            height: ceil(textSize.height)
        )
    }
}

// MARK: - Selection Canvas View

private final class RegionSelectionCanvasView: NSView {
    private let displayID: CGDirectDisplayID
    private let backingScaleFactor: CGFloat
    private let topBarInset: CGFloat
    private let showInitialHint: Bool

    var onComplete: ((ScreenRegionSelection?) -> Void)?
    var onCancel: (() -> Void)?

    private var dragOrigin: CGPoint?
    private var dragCurrent: CGPoint?

    private let shapeHostView = NSView(frame: .zero)
    private let dimLayer = CAShapeLayer()
    private let outerBorderLayer = CAShapeLayer()
    private let innerBorderLayer = CAShapeLayer()
    private let dimensionsPill: OverlayPillView
    private let hintPill: OverlayPillView

    init(
        frame: NSRect,
        displayID: CGDirectDisplayID,
        backingScaleFactor: CGFloat,
        topBarInset: CGFloat,
        showInitialHint: Bool
    ) {
        self.displayID = displayID
        self.backingScaleFactor = backingScaleFactor
        self.topBarInset = topBarInset
        self.showInitialHint = showInitialHint
        self.dimensionsPill = OverlayPillView(
            text: "",
            font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            horizontalPadding: 8,
            verticalPadding: 4,
            cornerRadius: 5
        )
        self.hintPill = OverlayPillView(
            text: "Drag to capture text · Esc or right-click to cancel",
            font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            horizontalPadding: 14,
            verticalPadding: 7,
            cornerRadius: 9
        )
        super.init(frame: frame)

        wantsLayer = true
        layerContentsRedrawPolicy = .never

        shapeHostView.frame = bounds
        shapeHostView.autoresizingMask = [.width, .height]
        shapeHostView.wantsLayer = true
        shapeHostView.layerContentsRedrawPolicy = .never
        addSubview(shapeHostView)

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.20).cgColor

        outerBorderLayer.fillColor = nil
        outerBorderLayer.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        outerBorderLayer.lineWidth = 1.0

        innerBorderLayer.fillColor = nil
        innerBorderLayer.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        innerBorderLayer.lineWidth = 1.5

        shapeHostView.layer?.addSublayer(dimLayer)
        shapeHostView.layer?.addSublayer(outerBorderLayer)
        shapeHostView.layer?.addSublayer(innerBorderLayer)

        dimensionsPill.isHidden = true
        addSubview(dimensionsPill)

        hintPill.isHidden = !showInitialHint
        addSubview(hintPill)

        updateLayersAndPills()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func layout() {
        super.layout()
        updateLayersAndPills()
    }

    override func mouseDown(with event: NSEvent) {
        let point = clampedPoint(convert(event.locationInWindow, from: nil))
        dragOrigin = point
        dragCurrent = point
        hintPill.isHidden = true
        updateLayersAndPills()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        dragCurrent = clampedPoint(convert(event.locationInWindow, from: nil))
        updateLayersAndPills()
    }

    override func mouseUp(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        dragCurrent = clampedPoint(convert(event.locationInWindow, from: nil))
        let bottomLeftRect = currentSelectionRect
        dragOrigin = nil
        dragCurrent = nil

        guard let bottomLeftRect, bottomLeftRect.width >= 1, bottomLeftRect.height >= 1 else {
            onComplete?(nil)
            return
        }

        // Convert bottom-left AppKit coordinates to top-left display-local coordinates
        // matching `SCStreamConfiguration.sourceRect`.
        let topLeftRect = CGRect(
            x: bottomLeftRect.minX,
            y: bounds.height - bottomLeftRect.maxY,
            width: bottomLeftRect.width,
            height: bottomLeftRect.height
        ).integral

        let selection = ScreenRegionSelection(
            rect: topLeftRect,
            displayID: displayID,
            backingScaleFactor: backingScaleFactor
        )
        onComplete?(selection)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        }
    }

    // MARK: - GPU Layer Updates

    private func updateLayersAndPills() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        dimLayer.frame = bounds
        outerBorderLayer.frame = bounds
        innerBorderLayer.frame = bounds

        if let rect = currentSelectionRect, rect.width >= 1, rect.height >= 1 {
            let cutoutPath = CGMutablePath()
            cutoutPath.addRect(bounds)
            cutoutPath.addRect(rect)
            dimLayer.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
            dimLayer.path = cutoutPath

            outerBorderLayer.path = CGPath(rect: rect.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            innerBorderLayer.path = CGPath(rect: rect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
            outerBorderLayer.isHidden = false
            innerBorderLayer.isHidden = false

            updateDimensionsPill(for: rect)
        } else {
            dimLayer.fillColor = NSColor.black.withAlphaComponent(0.20).cgColor
            dimLayer.path = CGPath(rect: bounds, transform: nil)
            outerBorderLayer.path = nil
            innerBorderLayer.path = nil
            outerBorderLayer.isHidden = true
            innerBorderLayer.isHidden = true
            dimensionsPill.isHidden = true

            if showInitialHint && dragOrigin == nil {
                positionHintPill()
            }
        }

        CATransaction.commit()
    }

    private func positionHintPill() {
        let size = hintPill.frame.size
        let x = ((bounds.width - size.width) / 2).rounded()
        let y = max(16, (bounds.height - topBarInset - size.height - 28).rounded())
        hintPill.frame.origin = NSPoint(x: x, y: y)
        hintPill.isHidden = false
    }

    private func updateDimensionsPill(for rect: CGRect) {
        let pixelWidth = max(1, Int((rect.width * backingScaleFactor).rounded()))
        let pixelHeight = max(1, Int((rect.height * backingScaleFactor).rounded()))
        dimensionsPill.updateText("\(pixelWidth) × \(pixelHeight)")

        let pillSize = dimensionsPill.frame.size
        let margin: CGFloat = 8
        var pillX = rect.maxX - pillSize.width
        // Bottom-left origin: placing below the selection means subtracting from `rect.minY`.
        var pillY = rect.minY - pillSize.height - 6

        if pillY < bounds.minY + margin {
            pillY = rect.maxY + 6
        }
        if pillY + pillSize.height > bounds.maxY - margin {
            pillY = rect.minY + 6
        }

        pillX = min(max(pillX, bounds.minX + margin), bounds.maxX - pillSize.width - margin)
        pillY = min(max(pillY, bounds.minY + margin), bounds.maxY - pillSize.height - margin)

        dimensionsPill.frame.origin = NSPoint(x: pillX.rounded(), y: pillY.rounded())
        dimensionsPill.isHidden = false
    }

    // MARK: - Helpers

    private var currentSelectionRect: CGRect? {
        guard let origin = dragOrigin, let current = dragCurrent else { return nil }
        let x = min(origin.x, current.x)
        let y = min(origin.y, current.y)
        let width = abs(current.x - origin.x)
        let height = abs(current.y - origin.y)
        return CGRect(x: x, y: y, width: width, height: height).intersection(bounds)
    }

    private func clampedPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }
}
