import AppKit
import Foundation
import DieuthynoCore
import QuartzCore

// MARK: - Tilted Thumbnail Card (for Dropover-Style Fanned Stacks)

@MainActor
final class ShelfPreviewCardLayerView: NSView {
    private let imageContainer = NSView()
    private let imageView = NSImageView()

    private var isFramed = false

    var rotationDegrees: CGFloat = 0 {
        didSet { applyTransform() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        imageContainer.wantsLayer = true
        imageContainer.layer?.cornerRadius = 11
        imageContainer.layer?.cornerCurve = .continuous
        imageContainer.layer?.masksToBounds = true
        imageContainer.translatesAutoresizingMaskIntoConstraints = false

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false

        imageContainer.addSubview(imageView)
        addSubview(imageContainer)

        NSLayoutConstraint.activate([
            imageContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageContainer.topAnchor.constraint(equalTo: topAnchor),
            imageContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            imageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: imageContainer.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setImage(_ image: NSImage, framed: Bool) {
        imageView.image = image
        isFramed = framed
        updateFrameColors()
    }

    private func updateFrameColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isFramed {
                imageContainer.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.28).cgColor
                imageContainer.layer?.borderWidth = 0.75
                imageContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            } else {
                imageContainer.layer?.backgroundColor = NSColor.clear.cgColor
                imageContainer.layer?.borderWidth = 0
                imageContainer.layer?.borderColor = nil
            }
        }
    }

    override func layout() {
        super.layout()
        updateShadow()
        applyTransform()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadow()
        updateFrameColors()
    }

    private func updateShadow() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.28
            layer?.shadowRadius = 9
            layer?.shadowOffset = CGSize(width: 0, height: -4)
        }
    }

    private func applyTransform() {
        guard let layer else { return }
        if abs(rotationDegrees) < 0.01 {
            layer.transform = CATransform3DIdentity
            return
        }
        let radians = rotationDegrees * .pi / 180.0
        let midX = bounds.midX
        let midY = bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, midX, midY, 0)
        t = CATransform3DRotate(t, radians, 0, 0, 1)
        t = CATransform3DTranslate(t, -midX, -midY, 0)
        layer.transform = t
    }
}

// MARK: - Hero Floating Shelf Card (Dropover-Style Compact Mode)

@MainActor
final class ShelfHeroCardView: NSView, NSDraggingSource, ShelfDragOrigin {
    struct Callbacks {
        let onQuickLook: ([URL]) -> Void
        let onCopy: ([URL]) -> Void
        let onShare: ([URL], NSView) -> Void
        let onRevealInFinder: ([URL]) -> Void
        let onToggleExpand: () -> Void
        let onClearAll: () -> Void
        let onDragSessionActiveChanged: (Bool) -> Void
        let onDragOutCompleted: (Set<UUID>) -> Void
    }

    private let callbacks: Callbacks
    private let stageView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let countBadge = ShelfPillView()
    private let countBadgeLabel = NSTextField(labelWithString: "")
    private let quickActionsBar = ShelfFloatingPillBar()

    private var previewCardViews: [ShelfPreviewCardLayerView] = []
    private var currentItems: [ShelfItem] = []
    private var currentImages: [UUID: NSImage] = [:]
    private var mouseDownPoint: NSPoint?
    private var draggingItemIDs: Set<UUID> = []

    var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateHoverChrome(animated: true)
        }
    }

    init(callbacks: Callbacks) {
        self.callbacks = callbacks
        super.init(frame: .zero)
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(items: [ShelfItem], fallbackIcons: [UUID: NSImage], sizePreset: ShelfSizePreset) {
        currentItems = items
        currentImages = fallbackIcons
        rebuildStage(items: items, sizePreset: sizePreset)

        if let first = items.first, items.count == 1 {
            titleLabel.stringValue = first.displayName
            var parts = [first.kind.displayName]
            if let size = first.formattedByteSize {
                parts.append(size)
            }
            subtitleLabel.stringValue = parts.joined(separator: " · ")
            countBadge.isHidden = true
        } else {
            titleLabel.stringValue = "\(items.count) Items"
            let totalBytes = items.reduce(Int64(0)) { $0 + ($1.byteSize ?? 0) }
            if totalBytes > 0 {
                subtitleLabel.stringValue = "\(ShelfItem.formatByteCount(totalBytes)) · Drag out"
            } else {
                subtitleLabel.stringValue = "Drag anywhere to move"
            }
            countBadgeLabel.stringValue = "\(items.count)"
            countBadge.isHidden = false
        }

        updateHoverChrome(animated: false)
    }

    func updateThumbnail(_ image: NSImage, for itemID: UUID, at cardIndex: Int, framed: Bool) {
        currentImages[itemID] = image
        guard previewCardViews.indices.contains(cardIndex) else { return }
        previewCardViews[cardIndex].setImage(image, framed: framed)
    }

    // MARK: - Pointer & Drag-Out

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, !currentItems.isEmpty {
            callbacks.onQuickLook(currentItems.map(\.fileURL))
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        guard !currentItems.isEmpty else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = currentItems.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let image = currentImages[item.id] ?? NSWorkspace.shared.icon(forFile: item.fileURL.path)
            let side: CGFloat = 48
            let offset = CGFloat(min(index, 5)) * 4
            draggingItem.setDraggingFrame(
                NSRect(
                    x: start.x - side / 2 + offset,
                    y: start.y - side / 2 + offset,
                    width: side,
                    height: side
                ),
                contents: image
            )
            return draggingItem
        }

        draggingItemIDs = Set(currentItems.map(\.id))
        callbacks.onDragSessionActiveChanged(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !currentItems.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: "Quick Look", action: #selector(quickLookTapped(_:))))
        menu.addItem(makeMenuItem(title: currentItems.count > 1 ? "Copy All" : "Copy", action: #selector(copyTapped(_:))))
        menu.addItem(makeMenuItem(title: "Share…", action: #selector(shareFromMenuTapped(_:))))
        menu.addItem(makeMenuItem(title: "Reveal in Finder", action: #selector(revealTapped(_:))))
        if currentItems.count >= 2 {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: "Browse Individual Items", action: #selector(expandTapped(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: "Clear Shelf", action: #selector(clearTapped(_:))))
        return menu
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        callbacks.onDragSessionActiveChanged(false)
        let ids = draggingItemIDs
        draggingItemIDs.removeAll()
        if operation != [] && !ids.isEmpty {
            callbacks.onDragOutCompleted(ids)
        }
    }

    // MARK: - UI Construction

    private func buildUI() {
        stageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stageView)

        countBadge.fillColor = .controlAccentColor
        countBadge.translatesAutoresizingMaskIntoConstraints = false
        countBadge.toolTip = "Click to browse individual items"
        countBadge.onClicked = { [weak self] in
            self?.callbacks.onToggleExpand()
        }

        countBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        countBadgeLabel.textColor = .white
        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        countBadge.addSubview(countBadgeLabel)

        NSLayoutConstraint.activate([
            countBadgeLabel.leadingAnchor.constraint(equalTo: countBadge.leadingAnchor, constant: 7),
            countBadgeLabel.trailingAnchor.constraint(equalTo: countBadge.trailingAnchor, constant: -7),
            countBadgeLabel.topAnchor.constraint(equalTo: countBadge.topAnchor, constant: 2),
            countBadgeLabel.bottomAnchor.constraint(equalTo: countBadge.bottomAnchor, constant: -2)
        ])

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(countBadge)

        let clearBtn = ShelfCircleIconButton(
            symbolName: "trash",
            pointSize: 10,
            weight: .medium,
            diameter: 24,
            tooltip: "Clear Shelf (keeps original files)",
            target: self,
            action: #selector(clearTapped(_:))
        )
        clearBtn.isDestructive = true

        let buttons: [ShelfCircleIconButton] = [
            ShelfCircleIconButton(
                symbolName: "eye",
                pointSize: 10.5,
                weight: .medium,
                diameter: 24,
                tooltip: "Quick Look (Space)",
                target: self,
                action: #selector(quickLookTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "doc.on.doc",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Copy (⌘C)",
                target: self,
                action: #selector(copyTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "square.and.arrow.up",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Share",
                target: self,
                action: #selector(shareTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "folder",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Reveal in Finder",
                target: self,
                action: #selector(revealTapped(_:))
            ),
            clearBtn
        ]
        for btn in buttons {
            btn.baseFillAlpha = 0.0
            btn.hoverFillAlpha = 0.14
        }

        let actionStack = NSStackView(views: buttons)
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 2
        actionStack.translatesAutoresizingMaskIntoConstraints = false

        quickActionsBar.translatesAutoresizingMaskIntoConstraints = false
        quickActionsBar.alphaValue = 0
        quickActionsBar.addSubview(actionStack)
        addSubview(quickActionsBar)

        NSLayoutConstraint.activate([
            stageView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stageView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -8),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            titleLabel.bottomAnchor.constraint(equalTo: subtitleLabel.topAnchor, constant: -2),

            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            subtitleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -13),

            countBadge.centerXAnchor.constraint(equalTo: stageView.centerXAnchor, constant: 34),
            countBadge.centerYAnchor.constraint(equalTo: stageView.centerYAnchor, constant: -34),

            actionStack.leadingAnchor.constraint(equalTo: quickActionsBar.leadingAnchor, constant: 4),
            actionStack.trailingAnchor.constraint(equalTo: quickActionsBar.trailingAnchor, constant: -4),
            actionStack.topAnchor.constraint(equalTo: quickActionsBar.topAnchor, constant: 3),
            actionStack.bottomAnchor.constraint(equalTo: quickActionsBar.bottomAnchor, constant: -3),

            quickActionsBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            quickActionsBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    private func rebuildStage(items: [ShelfItem], sizePreset: ShelfSizePreset) {
        for view in previewCardViews {
            view.removeFromSuperview()
        }
        previewCardViews.removeAll()

        let baseSide: CGFloat
        switch sizePreset {
        case .compact: baseSide = items.count == 1 ? 74 : 66
        case .standard: baseSide = items.count == 1 ? 86 : 76
        case .large: baseSide = items.count == 1 ? 102 : 88
        }

        let visibleItems = Array(items.prefix(3))
        guard !visibleItems.isEmpty else { return }

        // Render back-to-front so `visibleItems[0]` sits cleanly on top of the fanned stack.
        let orderedForDisplay: [(sourceIndex: Int, item: ShelfItem, angle: CGFloat, dx: CGFloat, dy: CGFloat)]
        switch visibleItems.count {
        case 1:
            orderedForDisplay = [
                (0, visibleItems[0], 0, 0, 0)
            ]
        case 2:
            orderedForDisplay = [
                (1, visibleItems[1], 8.5, 11, 2),
                (0, visibleItems[0], -3.5, -5, -1)
            ]
        default:
            orderedForDisplay = [
                (2, visibleItems[2], -10.0, -13, 3),
                (1, visibleItems[1], 9.5, 13, 2),
                (0, visibleItems[0], 0, 0, -2)
            ]
        }

        // Keep `previewCardViews` indexed by `sourceIndex` so async thumbnail updates hit the right card.
        var byIndex: [Int: ShelfPreviewCardLayerView] = [:]
        for spec in orderedForDisplay {
            let card = ShelfPreviewCardLayerView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.rotationDegrees = spec.angle
            let icon = currentImages[spec.item.id] ?? NSWorkspace.shared.icon(forFile: spec.item.fileURL.path)
            let isFramed = spec.item.kind == .image || visibleItems.count > 1
            card.setImage(icon, framed: isFramed)
            stageView.addSubview(card)

            NSLayoutConstraint.activate([
                card.widthAnchor.constraint(equalToConstant: baseSide),
                card.heightAnchor.constraint(equalToConstant: baseSide),
                card.centerXAnchor.constraint(equalTo: stageView.centerXAnchor, constant: spec.dx),
                card.centerYAnchor.constraint(equalTo: stageView.centerYAnchor, constant: spec.dy)
            ])
            byIndex[spec.sourceIndex] = card
        }

        previewCardViews = (0..<visibleItems.count).compactMap { byIndex[$0] }
    }

    private func updateHoverChrome(animated: Bool) {
        let showActions = isHovered && !currentItems.isEmpty
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                quickActionsBar.animator().alphaValue = showActions ? 1.0 : 0.0
                subtitleLabel.animator().alphaValue = showActions ? 0.0 : 1.0
            }
        } else {
            quickActionsBar.alphaValue = showActions ? 1.0 : 0.0
            subtitleLabel.alphaValue = showActions ? 0.0 : 1.0
        }
    }

    private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickLookTapped(_ sender: Any?) {
        callbacks.onQuickLook(currentItems.map(\.fileURL))
    }

    @objc private func copyTapped(_ sender: Any?) {
        callbacks.onCopy(currentItems.map(\.fileURL))
    }

    @objc private func shareTapped(_ sender: Any?) {
        let anchor = (sender as? NSView) ?? self
        callbacks.onShare(currentItems.map(\.fileURL), anchor)
    }

    @objc private func shareFromMenuTapped(_ sender: Any?) {
        callbacks.onShare(currentItems.map(\.fileURL), self)
    }

    @objc private func revealTapped(_ sender: Any?) {
        callbacks.onRevealInFinder(currentItems.map(\.fileURL))
    }

    @objc private func expandTapped(_ sender: Any?) {
        callbacks.onToggleExpand()
    }

    @objc private func clearTapped(_ sender: Any?) {
        callbacks.onClearAll()
    }
}

