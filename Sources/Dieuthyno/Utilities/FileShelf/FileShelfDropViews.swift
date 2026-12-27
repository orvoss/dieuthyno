import AppKit
import Foundation
import DieuthynoCore
import QuartzCore

// MARK: - Drop Payload

enum ShelfDropPayload {
    case fileURLs([URL])
    case filePromises([NSFilePromiseReceiver])
    case imageData(Data, fileExtension: String, suggestedName: String?)
    case webURL(URL, title: String?)
    case textSnippet(String)
}

/// Marker protocol implemented by drag sources inside the File Shelf so the drop container
/// ignores drags that originated from the shelf itself.
@MainActor
protocol ShelfDragOrigin: AnyObject {}

// MARK: - Supporting AppKit Views

/// Flipped document container so vertical stack items anchor at the top of `NSScrollView`.
@MainActor
final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Small pill badge used for item count and stack count.
@MainActor
final class ShelfPillView: NSView {
    var fillColor: NSColor = NSColor.labelColor.withAlphaComponent(0.10) {
        didSet { needsDisplay = true }
    }

    var onClicked: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = fillColor.cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let onClicked {
            onClicked()
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Subtle circular translucent icon button used for floating corner and quick-action controls.
@MainActor
final class ShelfCircleIconButton: NSButton {
    private var trackingAreaRef: NSTrackingArea?
    private var isPointerInside: Bool = false {
        didSet {
            guard isPointerInside != oldValue else { return }
            needsDisplay = true
        }
    }

    var baseFillAlpha: CGFloat = 0.08 {
        didSet { needsDisplay = true }
    }

    var hoverFillAlpha: CGFloat = 0.18 {
        didSet { needsDisplay = true }
    }

    var isDestructive: Bool = false {
        didSet { needsDisplay = true }
    }

    init(
        symbolName: String,
        pointSize: CGFloat = 10.5,
        weight: NSFont.Weight = .semibold,
        diameter: CGFloat = 22,
        tooltip: String,
        target: AnyObject?,
        action: Selector
    ) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        imagePosition = .imageOnly
        self.target = target
        self.action = action
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) ?? NSImage()
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        contentTintColor = .secondaryLabelColor
        toolTip = tooltip
        setAccessibilityLabel(tooltip)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            if isPointerInside && isEnabled {
                if isDestructive {
                    layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.18).cgColor
                    contentTintColor = .systemRed
                } else {
                    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hoverFillAlpha).cgColor
                    contentTintColor = .labelColor
                }
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(baseFillAlpha).cgColor
                contentTintColor = .secondaryLabelColor
            }
        }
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
        isPointerInside = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
    }
}

/// Soft frosted glass pill container for hover quick-action bars.
@MainActor
final class ShelfFloatingPillBar: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = (isDark
                ? NSColor.black.withAlphaComponent(0.42)
                : NSColor.white.withAlphaComponent(0.76)).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }
}

/// Translucent floating frosted-glass backdrop that doubles as the native AppKit `NSDraggingDestination`.
@MainActor
final class ShelfDropBackdropView: NSVisualEffectView {
    var onDropPayload: ((ShelfDropPayload) -> Bool)?
    var onDropTargetChanged: ((Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    private(set) var isTargetedForDrop: Bool = false {
        didSet {
            guard isTargetedForDrop != oldValue else { return }
            updateBorder()
            onDropTargetChanged?(isTargetedForDrop)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDropTypes()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureDropTypes() {
        registerForDraggedTypes(ShelfPasteboardPayloadExtractor.draggedTypes)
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
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isTargetedForDrop {
                layer?.borderWidth = 2.0
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.95).cgColor
            } else {
                layer?.borderWidth = 0.75
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.10)).cgColor
            }
        }
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is ShelfDragOrigin {
            isTargetedForDrop = false
            return []
        }
        guard canAcceptPasteboard(sender.draggingPasteboard) else {
            isTargetedForDrop = false
            return []
        }
        isTargetedForDrop = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is ShelfDragOrigin {
            return []
        }
        return isTargetedForDrop ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargetedForDrop = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isTargetedForDrop = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargetedForDrop = false
        if sender.draggingSource is ShelfDragOrigin {
            return false
        }

        guard let payload = ShelfPasteboardPayloadExtractor.extractPayload(from: sender.draggingPasteboard) else {
            return false
        }
        return onDropPayload?(payload) ?? false
    }

    private func canAcceptPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        ShelfPasteboardPayloadExtractor.canAccept(pasteboard)
    }
}

// MARK: - Empty Drop Target (Dropover-Style Dashed Well)

@MainActor
final class ShelfEmptyDropView: NSView {
    private let dashedBorderLayer = CAShapeLayer()
    private let iconWell = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Drop Here")
    private let subtitleLabel = NSTextField(labelWithString: "Files, images, links, text")

    var isDropTargeted: Bool = false {
        didSet {
            guard isDropTargeted != oldValue else { return }
            updateDropTargetAppearance(animated: true)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        updateDashedPath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDropTargetAppearance(animated: false)
    }

    private func buildUI() {
        dashedBorderLayer.fillColor = NSColor.clear.cgColor
        dashedBorderLayer.lineDashPattern = [5, 4]
        dashedBorderLayer.lineCap = .round
        layer?.addSublayer(dashedBorderLayer)

        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 22
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 2

        let stack = NSStackView(views: [iconWell, titleLabel, subtitleLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: iconWell)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14)
        ])

        updateDropTargetAppearance(animated: false)
    }

    private func updateDashedPath() {
        let insetRect = bounds.insetBy(dx: 1, dy: 1)
        guard insetRect.width > 4, insetRect.height > 4 else { return }
        dashedBorderLayer.frame = bounds
        dashedBorderLayer.path = CGPath(
            roundedRect: insetRect,
            cornerWidth: 14,
            cornerHeight: 14,
            transform: nil
        )
    }

    private func updateDropTargetAppearance(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isDropTargeted {
                dashedBorderLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.90).cgColor
                dashedBorderLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
                dashedBorderLayer.lineWidth = 2.0
                iconWell.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                iconView.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
                iconView.contentTintColor = .controlAccentColor
                titleLabel.stringValue = "Release to Stage"
                titleLabel.textColor = .controlAccentColor
                subtitleLabel.alphaValue = 0.0
            } else {
                dashedBorderLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
                dashedBorderLayer.fillColor = NSColor.labelColor.withAlphaComponent(0.025).cgColor
                dashedBorderLayer.lineWidth = 1.25
                iconWell.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
                iconView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
                iconView.contentTintColor = .secondaryLabelColor
                titleLabel.stringValue = "Drop Here"
                titleLabel.textColor = .labelColor
                subtitleLabel.alphaValue = 1.0
            }
        }

        if animated, let wellLayer = iconWell.layer {
            let animation = CABasicAnimation(keyPath: "transform")
            let midX = iconWell.bounds.midX
            let midY = iconWell.bounds.midY
            let scale: CGFloat = isDropTargeted ? 1.12 : 1.0
            let fromScale: CGFloat = isDropTargeted ? 0.96 : 1.08
            animation.fromValue = NSValue(caTransform3D: Self.centeredScaleTransform(scale: fromScale, midX: midX, midY: midY))
            animation.toValue = NSValue(caTransform3D: Self.centeredScaleTransform(scale: scale, midX: midX, midY: midY))
            animation.duration = 0.16
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            wellLayer.transform = Self.centeredScaleTransform(scale: scale, midX: midX, midY: midY)
            wellLayer.add(animation, forKey: "dropPulse")
        }
    }

    static func centeredScaleTransform(scale: CGFloat, midX: CGFloat, midY: CGFloat) -> CATransform3D {
        // Each call prepends, so this reads last-applied first.
        let fromOrigin = CATransform3DMakeTranslation(midX, midY, 0)
        let scaled = CATransform3DScale(fromOrigin, scale, scale, 1)
        return CATransform3DTranslate(scaled, -midX, -midY, 0)
    }
}

// MARK: - Non-Empty Drop Highlight Overlay

@MainActor
final class ShelfDropOverlayView: NSView {
    private let pill = ShelfPillView()
    private let label = NSTextField(labelWithString: "Drop to Add")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true

        pill.fillColor = .controlAccentColor
        pill.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false

        pill.addSubview(label)
        addSubview(pill)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4),

            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

