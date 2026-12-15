import AppKit
import Foundation
import DieuthynoCore
import QuartzCore

// MARK: - Shared Pasteboard Extraction

@MainActor
enum ShelfPasteboardPayloadExtractor {
    static var draggedTypes: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            .png,
            .tiff,
            .URL,
            .string
        ]
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        }
        types.append(contentsOf: promiseTypes)
        return types
    }

    static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return true
        }
        if pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) {
            return true
        }
        if pasteboard.availableType(from: [.png, .tiff]) != nil {
            return true
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           urls.contains(where: {
               let scheme = $0.scheme?.lowercased()
               return scheme == "http" || scheme == "https"
           })
        {
            return true
        }
        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }
        return false
    }

    static func extractPayload(from pasteboard: NSPasteboard) -> ShelfDropPayload? {
        // 1. Direct local file URLs (lightweight references without duplication).
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            return .fileURLs(fileURLs)
        }

        // 2. Promised files (Photos, Mail attachments, browser image drags, etc.).
        if let promises = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver], !promises.isEmpty {
            return .filePromises(promises)
        }

        // 3. Raw image data (PNG or TIFF).
        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return .imageData(pngData, fileExtension: "png", suggestedName: nil)
        }
        if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty {
            if let bitmap = NSBitmapImageRep(data: tiffData),
               let pngData = bitmap.representation(using: .png, properties: [:])
            {
                return .imageData(pngData, fileExtension: "png", suggestedName: nil)
            }
            return .imageData(tiffData, fileExtension: "tiff", suggestedName: nil)
        }

        // 4. Web URLs (http / https).
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let webURL = urls.first(where: {
               let scheme = $0.scheme?.lowercased()
               return scheme == "http" || scheme == "https"
           })
        {
            let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
            return .webURL(webURL, title: title)
        }

        // 5. Plain text snippets.
        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return .textSnippet(text)
        }

        return nil
    }
}

// MARK: - Non-Activating Quick Actions Panel

private final class FileShelfQuickActionsPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Circular Frosted Lightning Trigger Button

@MainActor
private final class ShelfQuickTriggerCircleView: NSView {
    static let diameter: CGFloat = 44

    var onClicked: (() -> Void)?
    var onDragEntered: (() -> Void)?
    var onContextMenuRequested: ((NSEvent) -> NSMenu?)?

    private let effectView = NSVisualEffectView()
    private let tintOverlay = NSView()
    private let iconView = NSImageView()
    private var trackingAreaRef: NSTrackingArea?

    private var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateAppearance(animated: true)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes(ShelfPasteboardPayloadExtractor.draggedTypes)
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func buildUI() {
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Self.diameter / 2
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false

        tintOverlay.wantsLayer = true
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(tintOverlay)

        iconView.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Quick Send")
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .bold)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(iconView)

        addSubview(effectView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),

            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintOverlay.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            tintOverlay.topAnchor.constraint(equalTo: effectView.topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),

            iconView.centerXAnchor.constraint(equalTo: effectView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        toolTip = "Quick Send — drag files here or click to send to apps"
        setAccessibilityRole(.button)
        setAccessibilityLabel("Quick Send")
        updateAppearance(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        onClicked?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenuRequested?(event)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ShelfPasteboardPayloadExtractor.canAccept(sender.draggingPasteboard) else {
            return []
        }
        onDragEntered?()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        ShelfPasteboardPayloadExtractor.canAccept(sender.draggingPasteboard) ? .copy : []
    }

    // MARK: - Appearance

    private func updateAppearance(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isDark {
                tintOverlay.layer?.backgroundColor = NSColor.black
                    .withAlphaComponent(isHovered ? 0.16 : 0.30).cgColor
                effectView.layer?.borderWidth = 1.0
                effectView.layer?.borderColor = NSColor.white
                    .withAlphaComponent(isHovered ? 0.36 : 0.22).cgColor
                iconView.contentTintColor = .white
            } else {
                tintOverlay.layer?.backgroundColor = NSColor.white
                    .withAlphaComponent(isHovered ? 0.45 : 0.28).cgColor
                effectView.layer?.borderWidth = 1.0
                effectView.layer?.borderColor = NSColor.black
                    .withAlphaComponent(isHovered ? 0.22 : 0.12).cgColor
                iconView.contentTintColor = .labelColor
            }
        }

        applyCenteredScale(isHovered ? 1.07 : 1.0, animated: animated)
    }

    private func applyCenteredScale(_ scale: CGFloat, animated: Bool) {
        guard let layer = effectView.layer else { return }
        let midX = effectView.bounds.midX
        let midY = effectView.bounds.midY
        var target = CATransform3DIdentity
        if abs(scale - 1.0) > 0.001 {
            target = CATransform3DTranslate(target, midX, midY, 0)
            target = CATransform3DScale(target, scale, scale, 1)
            target = CATransform3DTranslate(target, -midX, -midY, 0)
        }
        if animated {
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
            anim.toValue = NSValue(caTransform3D: target)
            anim.duration = 0.14
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.transform = target
            layer.add(anim, forKey: "hoverScale")
        } else {
            layer.transform = target
        }
    }
}

// MARK: - Circular Quick Action Bubble

@MainActor
private final class ShelfQuickActionBubbleView: NSView {
    static let diameter: CGFloat = 56
    private static let iconSize: CGFloat = 30

    let action: ShelfQuickAction

    var onClick: ((ShelfQuickAction, NSView) -> Void)?
    var onDropPayload: ((ShelfDropPayload, ShelfQuickAction, NSView, Bool) -> Bool)?
    var onDragTargetChanged: ((ShelfQuickAction, Bool) -> Void)?
    var onHoverChanged: ((ShelfQuickAction, Bool, ShelfQuickActionBubbleView) -> Void)?
    var onContextMenuRequested: ((ShelfQuickAction, NSEvent) -> NSMenu?)?

    private let effectView = NSVisualEffectView()
    private let tintOverlay = NSView()
    private let iconView = NSImageView()
    private let successBadge = NSImageView()
    private var trackingAreaRef: NSTrackingArea?
    private nonisolated(unsafe) var flashTask: Task<Void, Never>?

    private var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateAppearance(animated: true)
            onHoverChanged?(action, isHovered || isDragTargeted, self)
        }
    }

    private(set) var isDragTargeted: Bool = false {
        didSet {
            guard isDragTargeted != oldValue else { return }
            updateAppearance(animated: true)
            onDragTargetChanged?(action, isDragTargeted)
            onHoverChanged?(action, isHovered || isDragTargeted, self)
        }
    }

    private var isShowingSuccess: Bool = false {
        didSet {
            guard isShowingSuccess != oldValue else { return }
            updateAppearance(animated: true)
        }
    }

    init(action: ShelfQuickAction, icon: NSImage, hasStagedItems: Bool) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes(ShelfPasteboardPayloadExtractor.draggedTypes)
        buildUI(icon: icon, hasStagedItems: hasStagedItems)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        flashTask?.cancel()
    }

    func updateTooltip(hasStagedItems: Bool) {
        if hasStagedItems {
            toolTip = "Send staged items to \(action.displayName) (or drop files here)"
        } else {
            toolTip = "Drop files here to send to \(action.displayName)"
        }
    }

    func flashSuccess() {
        flashTask?.cancel()
        isShowingSuccess = true
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(520))
            guard !Task.isCancelled, let self else { return }
            self.isShowingSuccess = false
        }
    }

    private func buildUI(icon: NSImage, hasStagedItems: Bool) {
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Self.diameter / 2
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false

        tintOverlay.wantsLayer = true
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(tintOverlay)

        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(iconView)

        successBadge.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Sent")
        successBadge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        successBadge.contentTintColor = .white
        successBadge.alphaValue = 0
        successBadge.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(successBadge)

        addSubview(effectView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),

            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintOverlay.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            tintOverlay.topAnchor.constraint(equalTo: effectView.topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),

            iconView.centerXAnchor.constraint(equalTo: effectView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: effectView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSize),

            successBadge.centerXAnchor.constraint(equalTo: effectView.centerXAnchor),
            successBadge.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        updateTooltip(hasStagedItems: hasStagedItems)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Send to \(action.displayName)")
        updateAppearance(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(action, self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenuRequested?(action, event)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ShelfPasteboardPayloadExtractor.canAccept(sender.draggingPasteboard) else {
            isDragTargeted = false
            return []
        }
        isDragTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragTargeted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragTargeted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragTargeted = false
        guard let payload = ShelfPasteboardPayloadExtractor.extractPayload(from: sender.draggingPasteboard) else {
            return false
        }
        let isFromShelf = (sender.draggingSource is ShelfDragOrigin)
        let accepted = onDropPayload?(payload, action, self, isFromShelf) ?? false
        if accepted {
            flashSuccess()
        }
        return accepted
    }

    // MARK: - Appearance

    private func updateAppearance(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

            if isShowingSuccess {
                tintOverlay.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.55).cgColor
                effectView.layer?.borderWidth = 1.5
                effectView.layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.95).cgColor
                iconView.alphaValue = 0.0
                successBadge.alphaValue = 1.0
            } else if isDragTargeted {
                // Vibrant blue frosted glass highlight matching the hovered drop bubble state.
                tintOverlay.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.48).cgColor
                effectView.layer?.borderWidth = 1.5
                effectView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.95).cgColor
                iconView.alphaValue = 1.0
                successBadge.alphaValue = 0.0
            } else if isHovered {
                tintOverlay.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.10)
                    : NSColor.white.withAlphaComponent(0.48)).cgColor
                effectView.layer?.borderWidth = 1.25
                effectView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.36)
                    : NSColor.black.withAlphaComponent(0.22)).cgColor
                iconView.alphaValue = 1.0
                successBadge.alphaValue = 0.0
            } else {
                tintOverlay.layer?.backgroundColor = (isDark
                    ? NSColor.black.withAlphaComponent(0.30)
                    : NSColor.white.withAlphaComponent(0.26)).cgColor
                effectView.layer?.borderWidth = 1.0
                effectView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.20)
                    : NSColor.black.withAlphaComponent(0.12)).cgColor
                iconView.alphaValue = 1.0
                successBadge.alphaValue = 0.0
            }
        }

        let targetScale: CGFloat
        if isDragTargeted {
            targetScale = 1.08
        } else if isHovered || isShowingSuccess {
            targetScale = 1.05
        } else {
            targetScale = 1.0
        }
        applyCenteredScale(targetScale, animated: animated)
    }

    private func applyCenteredScale(_ scale: CGFloat, animated: Bool) {
        guard let layer = effectView.layer else { return }
        let midX = effectView.bounds.midX
        let midY = effectView.bounds.midY
        var target = CATransform3DIdentity
        if abs(scale - 1.0) > 0.001 {
            target = CATransform3DTranslate(target, midX, midY, 0)
            target = CATransform3DScale(target, scale, scale, 1)
            target = CATransform3DTranslate(target, -midX, -midY, 0)
        }
        if animated {
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
            anim.toValue = NSValue(caTransform3D: target)
            anim.duration = 0.14
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.transform = target
            layer.add(anim, forKey: "bubbleScale")
        } else {
            layer.transform = target
        }
    }
}

// MARK: - Expanded Container (Catches Drag Exit Across Bubble Gaps)

@MainActor
private final class ShelfQuickDockExpandedBackdrop: NSView {
    var onDragEnteredRow: (() -> Void)?
    var onDragExitedRow: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(ShelfPasteboardPayloadExtractor.draggedTypes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ShelfPasteboardPayloadExtractor.canAccept(sender.draggingPasteboard) else {
            return []
        }
        onDragEnteredRow?()
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExitedRow?()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragExitedRow?()
    }
}

// MARK: - Floating Hover Label Pill

@MainActor
private final class ShelfQuickLabelPillView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        updateAppearance()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = (isDark
                ? NSColor.black.withAlphaComponent(0.76)
                : NSColor.white.withAlphaComponent(0.90)).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.10)).cgColor
            label.textColor = isDark ? .white : .labelColor
        }
    }
}

// MARK: - Quick Actions Dock Controller

/// Manages the floating circular lightning trigger button and expandable Quick Send app bubbles
/// anchored beneath (or above when near the bottom edge) the File Shelf panel.
@MainActor
final class FileShelfQuickActionsDockController: NSObject {
    private static let bubbleSpacing: CGFloat = 8
    private static let horizontalPadding: CGFloat = 14
    private static let topPadding: CGFloat = 8
    private static let bottomLabelAreaHeight: CGFloat = 28
    private static let dragAutoCollapseDelay: Duration = .milliseconds(450)

    var onClickAction: ((ShelfQuickAction, NSView) -> Bool)?
    var onDropPayloadToAction: ((ShelfDropPayload, ShelfQuickAction, NSView, Bool) -> Bool)?
    var onAddAppsRequested: (() -> Void)?
    var onRemoveActionRequested: ((String) -> Void)?
    var onResetActionsRequested: (() -> Void)?
    var onHideDockRequested: (() -> Void)?

    private let executor: FileShelfQuickActionExecutor
    private var actions: [ShelfQuickAction]
    private var isDockEnabled: Bool
    private var hasStagedItems: Bool = false

    private weak var parentPanel: NSWindow?
    private var dockPanel: FileShelfQuickActionsPanel?
    private var rootContainer: ShelfQuickDockExpandedBackdrop?
    private var triggerView: ShelfQuickTriggerCircleView?
    private var bubblesStack: NSStackView?
    private var bubbleViews: [ShelfQuickActionBubbleView] = []
    private var hoverLabelPill: ShelfQuickLabelPillView?
    private var hoverLabelCenterXConstraint: NSLayoutConstraint?
    private var hoverLabelVerticalConstraint: NSLayoutConstraint?

    private(set) var isExpanded: Bool = false
    private var expandedByDrag: Bool = false
    private var targetedBubbleIDs: Set<String> = []
    private var isPlacedAboveShelf: Bool = false
    private var autoCollapseTask: Task<Void, Never>?
    private var postSendCollapseTask: Task<Void, Never>?
    private var hintResetTask: Task<Void, Never>?
    private var contextMenuTargetActionID: String?

    init(
        actions: [ShelfQuickAction],
        isDockEnabled: Bool,
        executor: FileShelfQuickActionExecutor
    ) {
        self.actions = actions
        self.isDockEnabled = isDockEnabled
        self.executor = executor
        super.init()
    }

    var shouldDisplay: Bool {
        isDockEnabled && !actions.isEmpty
    }

    /// `true` whenever a drag is actively targeting the trigger/bubbles or holding the dock open.
    var isDragActive: Bool {
        !targetedBubbleIDs.isEmpty || (isExpanded && expandedByDrag)
    }

    // MARK: - Lifecycle & Synchronization

    func update(actions newActions: [ShelfQuickAction], isDockEnabled enabled: Bool, hasStagedItems: Bool) {
        let actionsChanged = (actions != newActions)
        let enabledChanged = (isDockEnabled != enabled)
        self.actions = newActions
        self.isDockEnabled = enabled
        self.hasStagedItems = hasStagedItems

        if !shouldDisplay {
            collapse(animated: false)
            detachAndOrderOut()
            return
        }

        if actionsChanged {
            rebuildBubbleViews()
        } else {
            for bubble in bubbleViews {
                bubble.updateTooltip(hasStagedItems: hasStagedItems)
            }
        }

        if let parentPanel, parentPanel.isVisible {
            if enabledChanged || dockPanel?.isVisible != true {
                attach(to: parentPanel, animated: false)
            } else if actionsChanged {
                reposition(relativeTo: parentPanel, animated: true)
            }
        }
    }

    func attach(to parent: NSWindow, animated: Bool) {
        parentPanel = parent
        guard shouldDisplay else {
            detachAndOrderOut()
            return
        }

        let panel = ensureDockPanel()
        reposition(relativeTo: parent, animated: false)

        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }

        if animated {
            panel.alphaValue = 0.0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.alphaValue = 1.0
            panel.orderFront(nil)
        }
        panel.invalidateShadow()
    }

    func reposition(relativeTo parent: NSWindow, animated: Bool) {
        parentPanel = parent
        guard shouldDisplay, let panel = dockPanel else { return }

        let size = currentPanelSize()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let shelfRect = ShelfRect(
            x: Double(parent.frame.origin.x),
            y: Double(parent.frame.origin.y),
            width: Double(parent.frame.size.width),
            height: Double(parent.frame.size.height)
        )
        let screenFrames = screens.map {
            ShelfRect(
                x: Double($0.frame.origin.x),
                y: Double($0.frame.origin.y),
                width: Double($0.frame.size.width),
                height: Double($0.frame.size.height)
            )
        }
        let center = ShelfPoint(x: shelfRect.midX, y: shelfRect.midY)
        let targetIndex = ShelfPlacementCalculator.screenIndex(for: center, in: screenFrames) ?? 0
        let visibleBounds = ShelfRect(
            x: Double(screens[targetIndex].visibleFrame.origin.x),
            y: Double(screens[targetIndex].visibleFrame.origin.y),
            width: Double(screens[targetIndex].visibleFrame.size.width),
            height: Double(screens[targetIndex].visibleFrame.size.height)
        )

        // Subtract our transparent vertical padding so the visual gap between the shelf card
        // and the circular button/bubbles stays crisp (~8pt).
        let effectiveGap = max(0, ShelfPlacementCalculator.defaultQuickDockGap - Double(Self.topPadding))
        let placement = ShelfPlacementCalculator.quickDockFrame(
            forShelfFrame: shelfRect,
            dockWidth: Double(size.width),
            dockHeight: Double(size.height),
            gap: effectiveGap,
            visibleBounds: visibleBounds,
            edgeInset: 6
        )

        isPlacedAboveShelf = placement.isAboveShelf
        updateHoverLabelVerticalConstraint()

        let targetFrame = NSRect(
            x: placement.frame.x,
            y: placement.frame.y,
            width: placement.frame.width,
            height: placement.frame.height
        )

        let dx = abs(panel.frame.origin.x - targetFrame.origin.x)
        let dy = abs(panel.frame.origin.y - targetFrame.origin.y)
        let dw = abs(panel.frame.size.width - targetFrame.size.width)
        let dh = abs(panel.frame.size.height - targetFrame.size.height)
        guard dx > 0.5 || dy > 0.5 || dw > 0.5 || dh > 0.5 else { return }

        panel.setFrame(targetFrame, display: true, animate: animated)
        panel.invalidateShadow()
    }

    func setExpanded(_ expand: Bool, byDrag: Bool, animated: Bool) {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
        postSendCollapseTask?.cancel()
        postSendCollapseTask = nil

        guard shouldDisplay else { return }

        if expand {
            if isExpanded {
                if byDrag {
                    expandedByDrag = true
                }
                return
            }
            isExpanded = true
            expandedByDrag = byDrag
            triggerView?.isHidden = true
            bubblesStack?.isHidden = false
            hideHoverLabel(animated: false)

            if let parentPanel {
                reposition(relativeTo: parentPanel, animated: false)
            }
            if animated {
                animateBubblesIn()
            }
            dockPanel?.invalidateShadow()
        } else {
            collapse(animated: animated)
        }
    }

    func collapse(animated: Bool) {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
        postSendCollapseTask?.cancel()
        postSendCollapseTask = nil
        hintResetTask?.cancel()
        hintResetTask = nil
        targetedBubbleIDs.removeAll()
        expandedByDrag = false

        guard isExpanded else { return }
        isExpanded = false
        hideHoverLabel(animated: false)
        bubblesStack?.isHidden = true
        triggerView?.isHidden = false

        if let parentPanel, parentPanel.isVisible {
            reposition(relativeTo: parentPanel, animated: false)
        }
        if animated, let layer = triggerView?.layer {
            let midX = triggerView?.bounds.midX ?? 0
            let midY = triggerView?.bounds.midY ?? 0
            var from = CATransform3DIdentity
            from = CATransform3DTranslate(from, midX, midY, 0)
            from = CATransform3DScale(from, 0.82, 0.82, 1)
            from = CATransform3DTranslate(from, -midX, -midY, 0)
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: from)
            anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            anim.duration = 0.14
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "triggerRestore")
        }
        dockPanel?.invalidateShadow()
    }

    func fadeOut(duration: TimeInterval = 0.12) {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
        postSendCollapseTask?.cancel()
        postSendCollapseTask = nil
        guard let panel = dockPanel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }
    }

    func detachAndOrderOut() {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
        postSendCollapseTask?.cancel()
        postSendCollapseTask = nil
        hintResetTask?.cancel()
        hintResetTask = nil
        targetedBubbleIDs.removeAll()
        expandedByDrag = false

        if isExpanded {
            isExpanded = false
            bubblesStack?.isHidden = true
            triggerView?.isHidden = false
            hideHoverLabel(animated: false)
        }

        if let panel = dockPanel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.alphaValue = 1.0
        }
    }

    func tearDown() {
        detachAndOrderOut()
        dockPanel?.contentView = nil
        dockPanel = nil
        rootContainer = nil
        triggerView = nil
        bubblesStack = nil
        bubbleViews.removeAll()
        hoverLabelPill = nil
        hoverLabelCenterXConstraint = nil
        hoverLabelVerticalConstraint = nil
        parentPanel = nil
    }

    // MARK: - Panel Construction

    private func ensureDockPanel() -> FileShelfQuickActionsPanel {
        if let existing = dockPanel {
            return existing
        }

        let initialSize = currentPanelSize()
        let panel = FileShelfQuickActionsPanel(
            contentRect: NSRect(origin: .zero, size: initialSize)
        )

        let root = ShelfQuickDockExpandedBackdrop(frame: NSRect(origin: .zero, size: initialSize))
        root.wantsLayer = true
        root.onDragEnteredRow = { [weak self] in
            self?.cancelAutoCollapse()
        }
        root.onDragExitedRow = { [weak self] in
            self?.scheduleAutoCollapseIfDragExpanded()
        }
        self.rootContainer = root

        let trigger = ShelfQuickTriggerCircleView()
        trigger.translatesAutoresizingMaskIntoConstraints = false
        trigger.onClicked = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isExpanded, byDrag: false, animated: true)
        }
        trigger.onDragEntered = { [weak self] in
            self?.setExpanded(true, byDrag: true, animated: true)
        }
        trigger.onContextMenuRequested = { [weak self] _ in
            self?.buildContextMenu(for: nil)
        }
        self.triggerView = trigger

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Self.bubbleSpacing
        stack.isHidden = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.bubblesStack = stack

        let pill = ShelfQuickLabelPillView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        self.hoverLabelPill = pill

        root.addSubview(trigger)
        root.addSubview(stack)
        root.addSubview(pill)

        let pillCenterX = pill.centerXAnchor.constraint(equalTo: root.centerXAnchor)
        self.hoverLabelCenterXConstraint = pillCenterX

        let pillVertical = pill.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4)
        self.hoverLabelVerticalConstraint = pillVertical

        NSLayoutConstraint.activate([
            trigger.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            trigger.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.topPadding),

            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.topPadding),
            stack.heightAnchor.constraint(equalToConstant: ShelfQuickActionBubbleView.diameter),

            pillCenterX,
            pillVertical,
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 6),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -6)
        ])

        panel.contentView = root
        self.dockPanel = panel
        rebuildBubbleViews()
        return panel
    }

    private func rebuildBubbleViews() {
        guard let stack = bubblesStack else { return }
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        bubbleViews.removeAll()

        for action in actions {
            let icon = executor.icon(for: action, size: 32)
            let bubble = ShelfQuickActionBubbleView(
                action: action,
                icon: icon,
                hasStagedItems: hasStagedItems
            )
            bubble.translatesAutoresizingMaskIntoConstraints = false
            bubble.onClick = { [weak self] clickedAction, anchor in
                self?.handleBubbleClicked(clickedAction, anchorView: anchor)
            }
            bubble.onDropPayload = { [weak self] payload, targetAction, anchor, isFromShelf in
                self?.handleBubbleDropped(
                    payload,
                    action: targetAction,
                    anchorView: anchor,
                    isFromShelf: isFromShelf
                ) ?? false
            }
            bubble.onDragTargetChanged = { [weak self] targetAction, targeted in
                self?.handleBubbleDragTargetChanged(actionID: targetAction.id, targeted: targeted)
            }
            bubble.onHoverChanged = { [weak self] hoveredAction, active, bubbleView in
                self?.handleBubbleHoverChanged(action: hoveredAction, active: active, bubbleView: bubbleView)
            }
            bubble.onContextMenuRequested = { [weak self] targetAction, _ in
                self?.buildContextMenu(for: targetAction)
            }
            stack.addArrangedSubview(bubble)
            bubbleViews.append(bubble)
        }
    }

    private func currentPanelSize() -> CGSize {
        if isExpanded {
            let count = max(1, actions.count)
            let rowWidth = CGFloat(count) * ShelfQuickActionBubbleView.diameter
                + CGFloat(max(0, count - 1)) * Self.bubbleSpacing
                + Self.horizontalPadding * 2
            let height = Self.topPadding
                + ShelfQuickActionBubbleView.diameter
                + Self.bottomLabelAreaHeight
            return CGSize(width: max(120, rowWidth), height: height)
        } else {
            let side = ShelfQuickTriggerCircleView.diameter + Self.topPadding * 2
            return CGSize(width: side, height: side)
        }
    }

    private func updateHoverLabelVerticalConstraint() {
        guard let pill = hoverLabelPill, let stack = bubblesStack else { return }
        hoverLabelVerticalConstraint?.isActive = false
        // Always place the label below the bubbles inside the reserved label area.
        let constraint = pill.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4)
        constraint.isActive = true
        hoverLabelVerticalConstraint = constraint
    }

    // MARK: - Interactions

    private func handleBubbleClicked(_ action: ShelfQuickAction, anchorView: NSView) {
        guard hasStagedItems else {
            showTransientHint("Drop files onto \(action.displayName) to send", relativeTo: anchorView)
            return
        }

        let dispatched = onClickAction?(action, anchorView) ?? false
        if dispatched {
            if let bubble = anchorView as? ShelfQuickActionBubbleView {
                bubble.flashSuccess()
            }
            // Keep Share Sheet anchored while the picker menu is open; collapse after a brief flash for others.
            if action.kind != .shareSheet {
                schedulePostSendCollapse()
            }
        }
    }

    private func handleBubbleDropped(
        _ payload: ShelfDropPayload,
        action: ShelfQuickAction,
        anchorView: NSView,
        isFromShelf: Bool
    ) -> Bool {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
        targetedBubbleIDs.removeAll()

        let accepted = onDropPayloadToAction?(payload, action, anchorView, isFromShelf) ?? false
        if accepted && action.kind != .shareSheet {
            schedulePostSendCollapse()
        } else if !accepted {
            scheduleAutoCollapseIfDragExpanded()
        }
        return accepted
    }

    private func handleBubbleDragTargetChanged(actionID: String, targeted: Bool) {
        if targeted {
            targetedBubbleIDs.insert(actionID)
            cancelAutoCollapse()
        } else {
            targetedBubbleIDs.remove(actionID)
            if targetedBubbleIDs.isEmpty {
                scheduleAutoCollapseIfDragExpanded()
            }
        }
    }

    private func handleBubbleHoverChanged(
        action: ShelfQuickAction,
        active: Bool,
        bubbleView: ShelfQuickActionBubbleView
    ) {
        guard isExpanded, let pill = hoverLabelPill, let root = rootContainer else { return }
        hintResetTask?.cancel()
        hintResetTask = nil

        if active {
            pill.text = action.displayName
            let bubbleCenterInRoot = root.convert(
                NSPoint(x: bubbleView.bounds.midX, y: bubbleView.bounds.midY),
                from: bubbleView
            )
            hoverLabelCenterXConstraint?.constant = bubbleCenterInRoot.x - root.bounds.midX
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                pill.animator().alphaValue = 1.0
            }
        } else {
            let anyStillActive = bubbleViews.contains { $0.isDragTargeted }
            if !anyStillActive {
                hideHoverLabel(animated: true)
            }
        }
    }

    private func showTransientHint(_ text: String, relativeTo anchorView: NSView) {
        guard isExpanded, let pill = hoverLabelPill, let root = rootContainer else { return }
        hintResetTask?.cancel()
        pill.text = text
        let anchorCenter = root.convert(
            NSPoint(x: anchorView.bounds.midX, y: anchorView.bounds.midY),
            from: anchorView
        )
        hoverLabelCenterXConstraint?.constant = anchorCenter.x - root.bounds.midX
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            pill.animator().alphaValue = 1.0
        }
        hintResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self else { return }
            self.hideHoverLabel(animated: true)
        }
    }

    private func hideHoverLabel(animated: Bool) {
        guard let pill = hoverLabelPill else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                pill.animator().alphaValue = 0.0
            }
        } else {
            pill.alphaValue = 0.0
        }
    }

    private func cancelAutoCollapse() {
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
    }

    private func scheduleAutoCollapseIfDragExpanded() {
        guard isExpanded, expandedByDrag, targetedBubbleIDs.isEmpty else { return }
        autoCollapseTask?.cancel()
        autoCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.dragAutoCollapseDelay)
            guard !Task.isCancelled, let self else { return }
            guard self.isExpanded, self.expandedByDrag, self.targetedBubbleIDs.isEmpty else { return }
            self.collapse(animated: true)
        }
    }

    private func schedulePostSendCollapse() {
        postSendCollapseTask?.cancel()
        postSendCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(560))
            guard !Task.isCancelled, let self else { return }
            self.collapse(animated: true)
        }
    }

    private func animateBubblesIn() {
        let count = bubbleViews.count
        guard count > 0 else { return }
        let centerIndex = CGFloat(count - 1) / 2.0

        for (index, bubble) in bubbleViews.enumerated() {
            guard let layer = bubble.layer else { continue }
            let delay = abs(CGFloat(index) - centerIndex) * 0.022
            let midX = bubble.bounds.midX > 0 ? bubble.bounds.midX : ShelfQuickActionBubbleView.diameter / 2
            let midY = bubble.bounds.midY > 0 ? bubble.bounds.midY : ShelfQuickActionBubbleView.diameter / 2

            var from = CATransform3DIdentity
            from = CATransform3DTranslate(from, midX, midY, 0)
            from = CATransform3DScale(from, 0.72, 0.72, 1)
            from = CATransform3DTranslate(from, -midX, -midY, 0)

            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: from)
            scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scaleAnim.duration = 0.18
            scaleAnim.beginTime = CACurrentMediaTime() + CFTimeInterval(delay)
            scaleAnim.fillMode = .backwards
            scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(scaleAnim, forKey: "bubbleExpandScale")

            let fadeAnim = CABasicAnimation(keyPath: "opacity")
            fadeAnim.fromValue = 0.0
            fadeAnim.toValue = 1.0
            fadeAnim.duration = 0.14
            fadeAnim.beginTime = CACurrentMediaTime() + CFTimeInterval(delay)
            fadeAnim.fillMode = .backwards
            layer.add(fadeAnim, forKey: "bubbleExpandFade")
        }
    }

    // MARK: - Context Menu

    private func buildContextMenu(for action: ShelfQuickAction?) -> NSMenu {
        let menu = NSMenu()
        contextMenuTargetActionID = action?.id

        if actions.count < ShelfQuickAction.maxActions {
            let addItem = NSMenuItem(title: "Add App…", action: #selector(contextAddAppTapped(_:)), keyEquivalent: "")
            addItem.target = self
            menu.addItem(addItem)
        }

        if let action {
            let removeItem = NSMenuItem(
                title: "Remove \"\(action.displayName)\"",
                action: #selector(contextRemoveActionTapped(_:)),
                keyEquivalent: ""
            )
            removeItem.target = self
            menu.addItem(removeItem)
        }

        if actions != ShelfQuickAction.defaultActions {
            let resetItem = NSMenuItem(
                title: "Reset Default Actions",
                action: #selector(contextResetActionsTapped(_:)),
                keyEquivalent: ""
            )
            resetItem.target = self
            menu.addItem(resetItem)
        }

        menu.addItem(.separator())

        let hideItem = NSMenuItem(
            title: "Hide Quick Send Button",
            action: #selector(contextHideDockTapped(_:)),
            keyEquivalent: ""
        )
        hideItem.target = self
        menu.addItem(hideItem)

        return menu
    }

    @objc private func contextAddAppTapped(_ sender: Any?) {
        onAddAppsRequested?()
    }

    @objc private func contextRemoveActionTapped(_ sender: Any?) {
        guard let id = contextMenuTargetActionID else { return }
        contextMenuTargetActionID = nil
        onRemoveActionRequested?(id)
    }

    @objc private func contextResetActionsTapped(_ sender: Any?) {
        onResetActionsRequested?()
    }

    @objc private func contextHideDockTapped(_ sender: Any?) {
        onHideDockRequested?()
    }
}
