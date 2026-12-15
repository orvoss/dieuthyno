import AppKit
import Foundation
import DieuthynoCore
import QuartzCore

extension FileShelfWindowController {
    // MARK: - Animations & Placement

    func animateEntrance(panel: FileShelfPanel) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }

        guard let layer = backdropView?.layer else { return }
        let midX = backdropView?.bounds.midX ?? 0
        let midY = backdropView?.bounds.midY ?? 0
        var fromTransform = CATransform3DIdentity
        fromTransform = CATransform3DTranslate(fromTransform, midX, midY, 0)
        fromTransform = CATransform3DScale(fromTransform, 0.92, 0.92, 1)
        fromTransform = CATransform3DTranslate(fromTransform, -midX, -midY, 0)

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scaleAnim.duration = 0.18
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(scaleAnim, forKey: "shelfEntranceScale")
    }

    func panelDimensions(for edge: ShelfEdge, expanded: Bool) -> (width: Double, height: Double) {
        if expanded && !edge.isHorizontal {
            return (
                configuration.sizePreset.expandedPanelWidth(for: edge),
                configuration.sizePreset.expandedPanelHeight(for: edge)
            )
        }
        return (
            configuration.sizePreset.panelWidth(for: edge),
            configuration.sizePreset.panelHeight(for: edge)
        )
    }

    func applyPlacement(to panel: FileShelfPanel, anchorCursor: NSPoint?, effectiveEdge: ShelfEdge) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let cursorPoint: ShelfPoint? = anchorCursor.map {
            ShelfPoint(x: Double($0.x), y: Double($0.y))
        }

        let screenFrames = screens.map { Self.shelfRect($0.frame) }
        let targetIndex: Int
        switch configuration.displayFollowMode {
        case .followCursor:
            if let cursorPoint {
                targetIndex = ShelfPlacementCalculator.screenIndex(for: cursorPoint, in: screenFrames) ?? 0
            } else {
                targetIndex = 0
            }
        case .primaryDisplay:
            targetIndex = 0
        }

        let visibleBounds = Self.shelfRect(screens[targetIndex].visibleFrame)
        let dims = panelDimensions(for: effectiveEdge, expanded: isExpandedList)

        let target = ShelfPlacementCalculator.frame(
            edge: effectiveEdge,
            width: dims.width,
            height: dims.height,
            visibleBounds: visibleBounds,
            cursor: cursorPoint
        )

        panel.setFrame(Self.nsRect(target), display: true)
    }

    func resizePanelInPlace(_ panel: FileShelfPanel, expanded: Bool, animated: Bool) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let currentRect = Self.shelfRect(panel.frame)
        let screenFrames = screens.map { Self.shelfRect($0.frame) }
        let center = ShelfPoint(x: currentRect.midX, y: currentRect.midY)
        let targetIndex = ShelfPlacementCalculator.screenIndex(for: center, in: screenFrames) ?? 0
        let visibleBounds = Self.shelfRect(screens[targetIndex].visibleFrame)
        let edge = activeEffectiveEdge ?? configuration.preferredEdge
        let dims = panelDimensions(for: edge, expanded: expanded)

        let nextRect = ShelfPlacementCalculator.resizedInPlace(
            from: currentRect,
            newWidth: dims.width,
            newHeight: dims.height,
            visibleBounds: visibleBounds
        )
        panel.setFrame(Self.nsRect(nextRect), display: true, animate: animated)
        quickActionsDock.reposition(relativeTo: panel, animated: animated)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as AnyObject? === panel, panel.isVisible else { return }
        quickActionsDock.reposition(relativeTo: panel, animated: false)
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel, notification.object as AnyObject? === panel, panel.isVisible else { return }
        quickActionsDock.reposition(relativeTo: panel, animated: false)
    }

    // MARK: - Panel Construction

    func ensurePanel() -> FileShelfPanel {
        if let existing = panel {
            return existing
        }

        let dims = panelDimensions(for: configuration.preferredEdge, expanded: isExpandedList)
        let newPanel = FileShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: dims.width, height: dims.height)
        )
        newPanel.delegate = self
        newPanel.contentMinSize = NSSize(width: 164, height: 150)
        newPanel.contentMaxSize = NSSize(width: 820, height: 740)
        newPanel.onRequestClose = { [weak self] in
            guard let self else { return }
            if self.quickActionsDock.isExpanded {
                self.quickActionsDock.collapse(animated: true)
            } else {
                self.hide()
            }
        }
        newPanel.onRequestQuickLook = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            self.previewFiles(self.currentItems.map(\.fileURL))
        }
        newPanel.onRequestCopyAll = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            _ = self.copyFilesToPasteboard(self.currentItems.map(\.fileURL))
        }
        newPanel.onRequestClearAll = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            self.onClearAll?()
        }
        newPanel.onAcceptsPreviewPanelControl = { [weak self] in
            !(self?.quickLookURLs.isEmpty ?? true)
        }
        newPanel.onBeginPreviewPanelControl = { [weak self] previewPanel in
            guard let self else { return }
            self.ownsQuickLookPanel = true
            previewPanel.dataSource = self
            previewPanel.delegate = self
            previewPanel.reloadData()
        }
        newPanel.onEndPreviewPanelControl = { [weak self] previewPanel in
            guard let self else { return }
            self.ownsQuickLookPanel = false
            previewPanel.dataSource = nil
            previewPanel.delegate = nil
        }
        newPanel.contentView = buildContentView()
        self.panel = newPanel
        return newPanel
    }

    func buildContentView() -> NSView {
        let backdrop = ShelfDropBackdropView()
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Self.cornerRadius
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.updateBorder()
        backdrop.onDropPayload = { [weak self] payload in
            self?.onDropPayload?(payload) ?? false
        }
        backdrop.onDropTargetChanged = { [weak self] targeted in
            self?.handleDropTargetChanged(targeted)
        }
        backdrop.onHoverChanged = { [weak self] hovered in
            self?.handleHoverChanged(hovered)
        }
        self.backdropView = backdrop

        // 1. Empty state drop zone
        let emptyView = ShelfEmptyDropView()
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        self.emptyDropView = emptyView

        // 2. Compact Dropover hero card (single item or fanned stack)
        let hero = ShelfHeroCardView(
            callbacks: ShelfHeroCardView.Callbacks(
                onQuickLook: { [weak self] urls in self?.previewFiles(urls) },
                onCopy: { [weak self] urls in _ = self?.copyFilesToPasteboard(urls) },
                onShare: { [weak self] urls, anchor in self?.shareFiles(urls, relativeTo: anchor) },
                onRevealInFinder: { [weak self] urls in self?.revealFilesInFinder(urls) },
                onToggleExpand: { [weak self] in self?.toggleExpandedListMode() },
                onClearAll: { [weak self] in self?.onClearAll?() },
                onDragSessionActiveChanged: { [weak self] active in self?.onDragSessionActiveChanged?(active) },
                onDragOutCompleted: { [weak self] ids in self?.onDragOutCompleted?(ids) }
            )
        )
        hero.translatesAutoresizingMaskIntoConstraints = false
        self.heroCardView = hero

        // 3. Expanded item list / horizontal strip container
        let listContainer = buildListContainer()
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        self.listContainerView = listContainer

        // 4. Drop highlight overlay for occupied shelf
        let overlay = ShelfDropOverlayView()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        self.dropOverlayView = overlay

        // 5. Minimal floating top controls (no heavy header bar or separator!)
        let closeBtn = ShelfCircleIconButton(
            symbolName: "xmark",
            pointSize: 9.0,
            weight: .bold,
            diameter: 20,
            tooltip: "Hide shelf (Esc)",
            target: self,
            action: #selector(closeTapped(_:))
        )
        self.closeButton = closeBtn

        let grip = ShelfPillView()
        grip.fillColor = NSColor.labelColor.withAlphaComponent(0.16)
        grip.translatesAutoresizingMaskIntoConstraints = false
        self.gripPill = grip

        let expandBtn = ShelfCircleIconButton(
            symbolName: "list.bullet",
            pointSize: 9.5,
            weight: .semibold,
            diameter: 20,
            tooltip: "Browse individual items",
            target: self,
            action: #selector(expandToggleTapped(_:))
        )
        self.expandButton = expandBtn

        let moreBtn = ShelfCircleIconButton(
            symbolName: "ellipsis",
            pointSize: 10.0,
            weight: .semibold,
            diameter: 20,
            tooltip: "Shelf actions",
            target: self,
            action: #selector(moreMenuTapped(_:))
        )
        self.moreButton = moreBtn

        let topRightControls = NSStackView(views: [expandBtn, moreBtn])
        topRightControls.orientation = .horizontal
        topRightControls.alignment = .centerY
        topRightControls.spacing = 4
        topRightControls.translatesAutoresizingMaskIntoConstraints = false

        backdrop.addSubview(emptyView)
        backdrop.addSubview(hero)
        backdrop.addSubview(listContainer)
        backdrop.addSubview(overlay)
        backdrop.addSubview(closeBtn)
        backdrop.addSubview(grip)
        backdrop.addSubview(topRightControls)

        NSLayoutConstraint.activate([
            emptyView.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            emptyView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 12),
            emptyView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -12),
            emptyView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -12),

            hero.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            hero.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            hero.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            hero.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            listContainer.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            listContainer.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            listContainer.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            overlay.topAnchor.constraint(equalTo: backdrop.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            closeBtn.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 9),
            closeBtn.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 9),

            grip.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            grip.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            grip.widthAnchor.constraint(equalToConstant: 28),
            grip.heightAnchor.constraint(equalToConstant: 4),

            topRightControls.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            topRightControls.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -9)
        ])

        return backdrop
    }

    func buildListContainer() -> NSView {
        let container = NSView()

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedClipDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        document.addSubview(stack)
        scroll.documentView = document

        let docWidthConstraint = document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        self.verticalDocumentWidthConstraint = docWidthConstraint

        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let countLabel = NSTextField(labelWithString: "0 items")
        countLabel.font = .systemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        self.listCountLabel = countLabel

        let dragAll = ShelfDragAllHandleView()
        dragAll.itemsProvider = { [weak self] in
            self?.currentItems ?? []
        }
        dragAll.onDragSessionActiveChanged = { [weak self] active in
            self?.onDragSessionActiveChanged?(active)
        }
        dragAll.onDragOutCompleted = { [weak self] ids in
            self?.onDragOutCompleted?(ids)
        }
        dragAll.translatesAutoresizingMaskIntoConstraints = false
        self.dragAllHandle = dragAll

        let clearBtn = ShelfCircleIconButton(
            symbolName: "trash",
            pointSize: 10,
            weight: .medium,
            diameter: 24,
            tooltip: "Clear shelf (keeps original files)",
            target: self,
            action: #selector(clearTapped(_:))
        )
        clearBtn.isDestructive = true

        footer.addSubview(countLabel)
        footer.addSubview(dragAll)
        footer.addSubview(clearBtn)

        container.addSubview(scroll)
        container.addSubview(footer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 36),

            countLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            countLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            dragAll.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            dragAll.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            clearBtn.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            clearBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        self.scrollView = scroll
        self.itemsStackView = stack
        self.listFooterView = footer
        rebuildLayoutOrientationIfNeeded()
        return container
    }

    func rebuildLayoutOrientationIfNeeded(effectiveEdge: ShelfEdge? = nil) {
        guard let scrollView, let itemsStackView else { return }
        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        if edge.isHorizontal {
            verticalDocumentWidthConstraint?.isActive = false
            scrollView.hasHorizontalScroller = true
            scrollView.hasVerticalScroller = false
            itemsStackView.orientation = .horizontal
            itemsStackView.alignment = .top
        } else {
            verticalDocumentWidthConstraint?.isActive = true
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
            itemsStackView.orientation = .vertical
            itemsStackView.alignment = .leading
        }
    }
}
