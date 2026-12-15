import AppKit
import Foundation
import DieuthynoCore
import QuartzCore

// MARK: - Draggable "Drag All" Footer Handle (Expanded / Horizontal Mode)

@MainActor
final class ShelfDragAllHandleView: NSView, NSDraggingSource, ShelfDragOrigin {
    var itemsProvider: (() -> [ShelfItem])?
    var onDragSessionActiveChanged: ((Bool) -> Void)?
    var onDragOutCompleted: ((Set<UUID>) -> Void)?

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "Drag All")
    private var mouseDownPoint: NSPoint?
    private var draggingItemIDs: Set<UUID> = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        toolTip = "Drag all staged items out at once"

        iconView.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Drag all")
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        iconView.contentTintColor = .controlAccentColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }

        let items = itemsProvider?() ?? []
        guard !items.isEmpty else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: item.fileURL.path)
            let side: CGFloat = 44
            icon.size = NSSize(width: side, height: side)
            let offset = CGFloat(min(index, 5)) * 4
            draggingItem.setDraggingFrame(
                NSRect(
                    x: start.x - side / 2 + offset,
                    y: start.y - side / 2 + offset,
                    width: side,
                    height: side
                ),
                contents: icon
            )
            return draggingItem
        }

        draggingItemIDs = Set(items.map(\.id))
        onDragSessionActiveChanged?(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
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
        onDragSessionActiveChanged?(false)
        let ids = draggingItemIDs
        draggingItemIDs.removeAll()
        if operation != [] && !ids.isEmpty {
            onDragOutCompleted?(ids)
        }
    }
}

// MARK: - Compact Draggable Entry Row (Expanded List & Horizontal Strip Mode)

@MainActor
final class ShelfDraggableEntryView: NSView, NSDraggingSource, ShelfDragOrigin {
    struct Callbacks {
        let onQuickLook: ([URL]) -> Void
        let onCopy: ([URL]) -> Void
        let onShare: ([URL], NSView) -> Void
        let onRevealInFinder: ([URL]) -> Void
        let onUngroup: ((UUID) -> Void)?
        let onRemove: (Set<UUID>) -> Void
        let onDragSessionActiveChanged: (Bool) -> Void
        let onDragOutCompleted: (Set<UUID>) -> Void
    }

    let entry: ShelfDisplayEntry

    private let callbacks: Callbacks
    private let thumbnailView = NSImageView()
    private let hoverActionsPill = ShelfFloatingPillBar()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                hoverActionsPill.animator().alphaValue = isHovered ? 1.0 : 0.0
            }
        }
    }
    private var mouseDownPoint: NSPoint?

    init(entry: ShelfDisplayEntry, initialIcon: NSImage, callbacks: Callbacks) {
        self.entry = entry
        self.callbacks = callbacks
        super.init(frame: .zero)
        wantsLayer = true
        buildUI(initialIcon: initialIcon)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 11
            layer?.cornerCurve = .continuous
            let alpha: CGFloat = isHovered ? 0.10 : 0.045
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(isHovered ? 0.55 : 0.22).cgColor
        }
    }

    func setThumbnail(_ image: NSImage) {
        thumbnailView.image = image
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
        if event.clickCount == 2 {
            callbacks.onQuickLook(entry.items.map(\.fileURL))
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = entry.items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let image: NSImage
            if index == 0, let thumb = thumbnailView.image {
                image = thumb
            } else {
                image = NSWorkspace.shared.icon(forFile: item.fileURL.path)
            }
            let side: CGFloat = 44
            let offset = CGFloat(min(index, 4)) * 4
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

        callbacks.onDragSessionActiveChanged(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: "Quick Look", action: #selector(quickLookTapped(_:))))
        menu.addItem(makeMenuItem(title: "Copy", action: #selector(copyTapped(_:))))
        menu.addItem(makeMenuItem(title: "Share…", action: #selector(shareFromMenuTapped(_:))))
        menu.addItem(makeMenuItem(title: "Reveal in Finder", action: #selector(revealTapped(_:))))

        if case .stack = entry {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: "Ungroup Stack", action: #selector(ungroupTapped(_:))))
        }

        menu.addItem(.separator())
        let removeTitle = entry.isStack ? "Remove Stack from Shelf" : "Remove from Shelf"
        menu.addItem(makeMenuItem(title: removeTitle, action: #selector(removeTapped(_:))))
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
        if operation != [] {
            callbacks.onDragOutCompleted(Set(entry.items.map(\.id)))
        }
    }

    private func buildUI(initialIcon: NSImage) {
        let thumbContainer = NSView()
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.image = initialIcon
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 7
        thumbnailView.layer?.cornerCurve = .continuous
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(thumbnailView)

        NSLayoutConstraint.activate([
            thumbContainer.widthAnchor.constraint(equalToConstant: 36),
            thumbContainer.heightAnchor.constraint(equalToConstant: 36),
            thumbnailView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor)
        ])

        if case .stack(let stack) = entry {
            let badgeLabel = NSTextField(labelWithString: "\(stack.count)")
            badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9, weight: .bold)
            badgeLabel.textColor = .white
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false

            let badge = ShelfPillView()
            badge.fillColor = .controlAccentColor
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(badgeLabel)
            thumbContainer.addSubview(badge)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 4.5),
                badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -4.5),
                badgeLabel.topAnchor.constraint(equalTo: badge.topAnchor, constant: 1),
                badgeLabel.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -1),
                badge.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: 2),
                badge.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: 2)
            ])
        }

        let titleField = NSTextField(labelWithString: entryTitle)
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleField = NSTextField(labelWithString: entrySubtitle)
        subtitleField.font = .systemFont(ofSize: 10.5)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.maximumNumberOfLines = 1
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleField, subtitleField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1.5
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let rowStack = NSStackView(views: [thumbContainer, textStack])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowStack)

        let removeBtn = ShelfCircleIconButton(
            symbolName: "xmark",
            pointSize: 9.5,
            weight: .semibold,
            diameter: 22,
            tooltip: "Remove from shelf",
            target: self,
            action: #selector(removeTapped(_:))
        )
        removeBtn.isDestructive = true

        let buttons: [ShelfCircleIconButton] = [
            ShelfCircleIconButton(
                symbolName: "eye",
                pointSize: 10,
                weight: .medium,
                diameter: 22,
                tooltip: "Quick Look",
                target: self,
                action: #selector(quickLookTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "doc.on.doc",
                pointSize: 9.5,
                weight: .medium,
                diameter: 22,
                tooltip: "Copy",
                target: self,
                action: #selector(copyTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "square.and.arrow.up",
                pointSize: 9.5,
                weight: .medium,
                diameter: 22,
                tooltip: "Share",
                target: self,
                action: #selector(shareTapped(_:))
            ),
            removeBtn
        ]
        for btn in buttons {
            btn.baseFillAlpha = 0.0
            btn.hoverFillAlpha = 0.14
        }

        let actionsRow = NSStackView(views: buttons)
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 1
        actionsRow.translatesAutoresizingMaskIntoConstraints = false

        hoverActionsPill.translatesAutoresizingMaskIntoConstraints = false
        hoverActionsPill.alphaValue = 0
        hoverActionsPill.addSubview(actionsRow)
        addSubview(hoverActionsPill)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),

            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            actionsRow.leadingAnchor.constraint(equalTo: hoverActionsPill.leadingAnchor, constant: 3),
            actionsRow.trailingAnchor.constraint(equalTo: hoverActionsPill.trailingAnchor, constant: -3),
            actionsRow.topAnchor.constraint(equalTo: hoverActionsPill.topAnchor, constant: 2),
            actionsRow.bottomAnchor.constraint(equalTo: hoverActionsPill.bottomAnchor, constant: -2),

            hoverActionsPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverActionsPill.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    private var entryTitle: String {
        switch entry {
        case .single(let item):
            return item.displayName
        case .stack(let stack):
            return stack.title
        }
    }

    private var entrySubtitle: String {
        switch entry {
        case .single(let item):
            var parts: [String] = [item.kind.displayName]
            if let size = item.formattedByteSize {
                parts.append(size)
            }
            if item.isManagedTemporaryFile {
                parts.append("Temporary")
            }
            return parts.joined(separator: " · ")
        case .stack(let stack):
            return stack.subtitle
        }
    }

    private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickLookTapped(_ sender: Any?) {
        callbacks.onQuickLook(entry.items.map(\.fileURL))
    }

    @objc private func copyTapped(_ sender: Any?) {
        callbacks.onCopy(entry.items.map(\.fileURL))
    }

    @objc private func shareTapped(_ sender: Any?) {
        let anchor = (sender as? NSView) ?? self
        callbacks.onShare(entry.items.map(\.fileURL), anchor)
    }

    @objc private func shareFromMenuTapped(_ sender: Any?) {
        callbacks.onShare(entry.items.map(\.fileURL), self)
    }

    @objc private func revealTapped(_ sender: Any?) {
        callbacks.onRevealInFinder(entry.items.map(\.fileURL))
    }

    @objc private func ungroupTapped(_ sender: Any?) {
        if case .stack(let stack) = entry {
            callbacks.onUngroup?(stack.id)
        }
    }

    @objc private func removeTapped(_ sender: Any?) {
        callbacks.onRemove(Set(entry.items.map(\.id)))
    }
}
