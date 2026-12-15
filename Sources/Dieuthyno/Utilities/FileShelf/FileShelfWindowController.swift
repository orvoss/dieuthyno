import AppKit
import Foundation
import DieuthynoCore
import QuartzCore
import QuickLookUI

// MARK: - Window Controller

/// Owns the floating Dropover-style File Shelf `NSPanel`, native drag-and-drop views,
/// fanned stack preview, expandable item list, Quick Look previewing, and Share Sheet presentation.
@MainActor
final class FileShelfWindowController: NSObject, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let cornerRadius: CGFloat = 20

    var onDropPayload: ((ShelfDropPayload) -> Bool)?
    var onDragSessionActiveChanged: ((Bool) -> Void)?
    var onDragOutCompleted: ((Set<UUID>) -> Void)?
    var onRemoveItems: ((Set<UUID>) -> Void)?
    var onGroupAll: (() -> Void)?
    var onUngroupStack: ((UUID) -> Void)?
    var onUngroupAll: (() -> Void)?
    var onClearAll: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?
    var onQuickActionClicked: ((ShelfQuickAction, NSView) -> Bool)?
    var onQuickActionDropPayload: ((ShelfDropPayload, ShelfQuickAction, NSView, Bool) -> Bool)?
    var onQuickSendAddApps: (() -> Void)?
    var onQuickSendRemoveAction: ((String) -> Void)?
    var onQuickSendResetActions: (() -> Void)?
    var onQuickSendHideDock: (() -> Void)?

    var configuration: FileShelfConfiguration
    let stagingManager: FileShelfStagingManager
    let quickActionsDock: FileShelfQuickActionsDockController

    var panel: FileShelfPanel?
    var backdropView: ShelfDropBackdropView?
    var closeButton: ShelfCircleIconButton?
    var expandButton: ShelfCircleIconButton?
    var moreButton: ShelfCircleIconButton?
    var gripPill: ShelfPillView?
    var emptyDropView: ShelfEmptyDropView?
    var heroCardView: ShelfHeroCardView?
    var dropOverlayView: ShelfDropOverlayView?

    var listContainerView: NSView?
    var scrollView: NSScrollView?
    var itemsStackView: NSStackView?
    var verticalDocumentWidthConstraint: NSLayoutConstraint?
    var listFooterView: NSView?
    var dragAllHandle: ShelfDragAllHandleView?
    var listCountLabel: NSTextField?

    var currentEntries: [ShelfDisplayEntry] = []
    var currentItems: [ShelfItem] = []
    var activeEffectiveEdge: ShelfEdge?
    var isExpandedList: Bool = false
    var isPanelHovered: Bool = false
    var visibilityGeneration: UInt64 = 0
    var thumbnailTasks: [Task<Void, Never>] = []
    var quickLookURLs: [URL] = []
    var ownsQuickLookPanel: Bool = false

    init(
        configuration: FileShelfConfiguration,
        stagingManager: FileShelfStagingManager,
        quickActionExecutor: FileShelfQuickActionExecutor
    ) {
        self.configuration = configuration
        self.stagingManager = stagingManager
        self.quickActionsDock = FileShelfQuickActionsDockController(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            executor: quickActionExecutor
        )
        super.init()
        wireQuickActionsDock()
    }

    func wireQuickActionsDock() {
        quickActionsDock.onClickAction = { [weak self] action, anchor in
            self?.onQuickActionClicked?(action, anchor) ?? false
        }
        quickActionsDock.onDropPayloadToAction = { [weak self] payload, action, anchor, isFromShelf in
            self?.onQuickActionDropPayload?(payload, action, anchor, isFromShelf) ?? false
        }
        quickActionsDock.onAddAppsRequested = { [weak self] in
            self?.onQuickSendAddApps?()
        }
        quickActionsDock.onRemoveActionRequested = { [weak self] actionID in
            self?.onQuickSendRemoveAction?(actionID)
        }
        quickActionsDock.onResetActionsRequested = { [weak self] in
            self?.onQuickSendResetActions?()
        }
        quickActionsDock.onHideDockRequested = { [weak self] in
            self?.onQuickSendHideDock?()
        }
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    var isDropTargeted: Bool {
        backdropView?.isTargetedForDrop == true || quickActionsDock.isDragActive
    }

    func apply(configuration newConfiguration: FileShelfConfiguration) {
        let layoutChanged = configuration.preferredEdge != newConfiguration.preferredEdge
            || configuration.sizePreset != newConfiguration.sizePreset
            || configuration.displayFollowMode != newConfiguration.displayFollowMode
        configuration = newConfiguration

        if configuration.preferredEdge.isHorizontal {
            isExpandedList = false
        }

        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !currentItems.isEmpty
        )

        if layoutChanged, let panel, panel.isVisible {
            activeEffectiveEdge = configuration.preferredEdge
            rebuildLayoutOrientationIfNeeded(effectiveEdge: configuration.preferredEdge)
            let anchor = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            applyPlacement(to: panel, anchorCursor: anchor, effectiveEdge: configuration.preferredEdge)
            renderCurrentState(effectiveEdge: configuration.preferredEdge)
            quickActionsDock.reposition(relativeTo: panel, animated: false)
        }
    }

    func show(nearCursor cursor: NSPoint? = nil, forceNearCursor: Bool = false) {
        let panel = ensurePanel()
        let wasVisible = panel.isVisible
        visibilityGeneration &+= 1

        if currentItems.count < 2 {
            isExpandedList = false
        }

        let effectiveEdge: ShelfEdge = forceNearCursor ? .nearCursor : configuration.preferredEdge
        activeEffectiveEdge = effectiveEdge
        rebuildLayoutOrientationIfNeeded(effectiveEdge: effectiveEdge)
        applyPlacement(
            to: panel,
            anchorCursor: cursor ?? NSEvent.mouseLocation,
            effectiveEdge: effectiveEdge
        )
        renderCurrentState(effectiveEdge: effectiveEdge)
        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !currentItems.isEmpty
        )

        if !wasVisible {
            panel.alphaValue = 0.0
            // `.orderFrontRegardless()` displays the non-activating panel even over full-screen apps
            // without stealing focus from Finder or interrupting an active drag session.
            panel.orderFrontRegardless()
            animateEntrance(panel: panel)
            quickActionsDock.attach(to: panel, animated: true)
            onVisibilityChanged?(true)
        } else {
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            quickActionsDock.attach(to: panel, animated: false)
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        dismissQuickLookIfOwned()
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration

        quickActionsDock.fadeOut(duration: 0.12)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, let panel, self.visibilityGeneration == expectedGeneration else { return }
                self.quickActionsDock.detachAndOrderOut()
                panel.orderOut(nil)
                panel.alphaValue = 1.0
                self.isPanelHovered = false
                self.activeEffectiveEdge = nil
                self.updateFloatingChromeVisibility(animated: false)
                self.onVisibilityChanged?(false)
            }
        })
    }

    func update(entries: [ShelfDisplayEntry], allItems: [ShelfItem]) {
        currentEntries = entries
        currentItems = allItems

        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !allItems.isEmpty
        )

        if allItems.count < 2 && isExpandedList {
            isExpandedList = false
            if let panel, panel.isVisible {
                resizePanelInPlace(panel, expanded: false, animated: true)
            }
        }

        guard panel != nil else { return }
        renderCurrentState()
    }

    func previewFiles(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        quickLookURLs = existing

        if let previewPanel = QLPreviewPanel.shared() {
            NSApp.activate(ignoringOtherApps: true)
            let hostPanel = ensurePanel()
            if !hostPanel.isVisible {
                show(nearCursor: nil)
            }
            hostPanel.makeKeyAndOrderFront(nil)
            previewPanel.updateController()
            previewPanel.currentPreviewItemIndex = 0
            previewPanel.reloadData()
            previewPanel.makeKeyAndOrderFront(nil)
        } else {
            launchQLManageFallback(urls: existing)
        }
    }

    func copyFilesToPasteboard(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects(urls as [NSURL])
    }

    func revealFilesInFinder(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    func shareFiles(_ urls: [URL], relativeTo anchorView: NSView) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        let picker = NSSharingServicePicker(items: existing)
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    func tearDown() {
        visibilityGeneration &+= 1
        activeEffectiveEdge = nil
        cancelThumbnailTasks()
        dismissQuickLookIfOwned()
        quickActionsDock.tearDown()
        panel?.orderOut(nil)
        panel?.delegate = nil
        panel?.onRequestClose = nil
        panel?.onRequestQuickLook = nil
        panel?.onRequestCopyAll = nil
        panel?.onRequestClearAll = nil
        panel?.onAcceptsPreviewPanelControl = nil
        panel?.onBeginPreviewPanelControl = nil
        panel?.onEndPreviewPanelControl = nil
        panel?.contentView = nil
        panel = nil
        backdropView = nil
        closeButton = nil
        expandButton = nil
        moreButton = nil
        gripPill = nil
        emptyDropView = nil
        heroCardView = nil
        dropOverlayView = nil
        listContainerView = nil
        scrollView = nil
        itemsStackView = nil
        verticalDocumentWidthConstraint = nil
        listFooterView = nil
        dragAllHandle = nil
        listCountLabel = nil
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            quickLookURLs.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            guard quickLookURLs.indices.contains(index) else { return nil }
            return quickLookURLs[index] as NSURL
        }
    }
}

extension FileShelfWindowController {
    // MARK: - Rendering

    func renderCurrentState(effectiveEdge: ShelfEdge? = nil) {
        cancelThumbnailTasks()

        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        let isEmpty = currentItems.isEmpty
        let useListMode = !isEmpty && (isExpandedList || edge.isHorizontal)

        emptyDropView?.isHidden = !isEmpty
        heroCardView?.isHidden = isEmpty || useListMode
        listContainerView?.isHidden = !useListMode
        dropOverlayView?.isHidden = !(backdropView?.isTargetedForDrop == true && !isEmpty)

        // Update top corner controls
        let canToggleExpand = currentItems.count >= 2 && !edge.isHorizontal
        expandButton?.isHidden = !canToggleExpand
        if isExpandedList {
            expandButton?.image = NSImage(
                systemSymbolName: "square.stack",
                accessibilityDescription: "Compact shelf card"
            )
            expandButton?.toolTip = "Compact shelf card"
        } else {
            expandButton?.image = NSImage(
                systemSymbolName: "list.bullet",
                accessibilityDescription: "Browse individual items"
            )
            expandButton?.toolTip = "Browse individual items"
        }

        moreButton?.isHidden = isEmpty
        updateFloatingChromeVisibility(animated: false)

        if isEmpty {
            return
        }

        if useListMode {
            let itemWord = currentItems.count == 1 ? "item" : "items"
            listCountLabel?.stringValue = "\(currentItems.count) \(itemWord)"
            dragAllHandle?.isHidden = currentItems.isEmpty
            renderListEntries(currentEntries, effectiveEdge: edge)
        } else {
            renderHeroCard()
        }
    }

    func renderHeroCard() {
        guard let heroCardView else { return }
        let backingScale = panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let previewItems = Array(currentItems.prefix(3))
        let thumbSide: CGFloat
        switch configuration.sizePreset {
        case .compact: thumbSide = 74
        case .standard: thumbSide = 86
        case .large: thumbSide = 102
        }
        let thumbSize = CGSize(width: thumbSide, height: thumbSide)

        var fallbacks: [UUID: NSImage] = [:]
        for item in previewItems {
            fallbacks[item.id] = stagingManager.fallbackIcon(for: item, size: thumbSize)
        }

        heroCardView.configure(
            items: currentItems,
            fallbackIcons: fallbacks,
            sizePreset: configuration.sizePreset
        )

        let multiCard = previewItems.count > 1
        for (index, item) in previewItems.enumerated() {
            let itemID = item.id
            let isFramed = item.kind == .image || multiCard
            let task = Task { @MainActor [weak self, weak heroCardView] in
                guard let self, let heroCardView else { return }
                let thumb = await self.stagingManager.thumbnail(
                    for: item,
                    size: thumbSize,
                    scale: backingScale
                )
                guard !Task.isCancelled else { return }
                heroCardView.updateThumbnail(thumb, for: itemID, at: index, framed: isFramed)
            }
            thumbnailTasks.append(task)
        }
    }

    func renderListEntries(_ entries: [ShelfDisplayEntry], effectiveEdge: ShelfEdge? = nil) {
        guard let stackView = itemsStackView, let scrollView else { return }
        cancelThumbnailTasks()
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        let isHorizontal = edge.isHorizontal
        let backingScale = panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for entry in entries {
            let leadItem = entry.items[0]
            let fallback = stagingManager.fallbackIcon(for: leadItem, size: CGSize(width: 36, height: 36))
            let callbacks = ShelfDraggableEntryView.Callbacks(
                onQuickLook: { [weak self] urls in self?.previewFiles(urls) },
                onCopy: { [weak self] urls in _ = self?.copyFilesToPasteboard(urls) },
                onShare: { [weak self] urls, anchor in self?.shareFiles(urls, relativeTo: anchor) },
                onRevealInFinder: { [weak self] urls in self?.revealFilesInFinder(urls) },
                onUngroup: { [weak self] groupID in self?.onUngroupStack?(groupID) },
                onRemove: { [weak self] ids in self?.onRemoveItems?(ids) },
                onDragSessionActiveChanged: { [weak self] active in self?.onDragSessionActiveChanged?(active) },
                onDragOutCompleted: { [weak self] ids in self?.onDragOutCompleted?(ids) }
            )

            let row = ShelfDraggableEntryView(entry: entry, initialIcon: fallback, callbacks: callbacks)
            row.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(row)
            if isHorizontal {
                row.widthAnchor.constraint(equalToConstant: 204).isActive = true
            } else {
                row.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -20).isActive = true
            }

            let task = Task { @MainActor [weak self, weak row] in
                guard let self, let row else { return }
                let thumb = await self.stagingManager.thumbnail(
                    for: leadItem,
                    size: CGSize(width: 36, height: 36),
                    scale: backingScale
                )
                guard !Task.isCancelled else { return }
                row.setThumbnail(thumb)
            }
            thumbnailTasks.append(task)
        }

        scrollView.documentView?.layoutSubtreeIfNeeded()
    }

    func handleDropTargetChanged(_ targeted: Bool) {
        emptyDropView?.isDropTargeted = targeted
        dropOverlayView?.isHidden = !(targeted && !currentItems.isEmpty)
    }

    func handleHoverChanged(_ hovered: Bool) {
        isPanelHovered = hovered
        heroCardView?.isHovered = hovered
        updateFloatingChromeVisibility(animated: true)
    }

    func updateFloatingChromeVisibility(animated: Bool) {
        let isEmpty = currentItems.isEmpty
        let closeAlpha: CGFloat = isPanelHovered ? 1.0 : (isEmpty ? 0.55 : 0.25)
        let rightAlpha: CGFloat = isPanelHovered ? 1.0 : (isExpandedList ? 0.75 : 0.25)
        let gripAlpha: CGFloat = isPanelHovered ? 0.95 : 0.45

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                closeButton?.animator().alphaValue = closeAlpha
                expandButton?.animator().alphaValue = rightAlpha
                moreButton?.animator().alphaValue = rightAlpha
                gripPill?.animator().alphaValue = gripAlpha
            }
        } else {
            closeButton?.alphaValue = closeAlpha
            expandButton?.alphaValue = rightAlpha
            moreButton?.alphaValue = rightAlpha
            gripPill?.alphaValue = gripAlpha
        }
    }

    func toggleExpandedListMode() {
        let edge = activeEffectiveEdge ?? configuration.preferredEdge
        guard currentItems.count >= 2, !edge.isHorizontal else { return }
        isExpandedList.toggle()
        if let panel, panel.isVisible {
            resizePanelInPlace(panel, expanded: isExpandedList, animated: true)
        }
        renderCurrentState(effectiveEdge: edge)
    }

    func cancelThumbnailTasks() {
        for task in thumbnailTasks {
            task.cancel()
        }
        thumbnailTasks.removeAll()
    }

    // MARK: - Quick Look Helpers

    func dismissQuickLookIfOwned() {
        quickLookURLs.removeAll()
        guard ownsQuickLookPanel,
              QLPreviewPanel.sharedPreviewPanelExists(),
              let previewPanel = QLPreviewPanel.shared()
        else { return }
        ownsQuickLookPanel = false
        previewPanel.orderOut(nil)
    }

    func launchQLManageFallback(urls: [URL]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-p"] + urls.map(\.path)
        try? process.run()
    }

    // MARK: - Top Control Actions

    @objc func closeTapped(_ sender: Any?) {
        hide()
    }

    @objc func expandToggleTapped(_ sender: Any?) {
        toggleExpandedListMode()
    }

    @objc func moreMenuTapped(_ sender: NSButton) {
        let menu = NSMenu()

        if !currentItems.isEmpty {
            menu.addItem(makeActionMenuItem(title: "Quick Look", action: #selector(quickLookAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: currentItems.count > 1 ? "Copy All" : "Copy", action: #selector(copyAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: "Share…", action: #selector(shareAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: "Reveal in Finder", action: #selector(revealAllTapped(_:))))
        }

        if currentItems.count >= 2 {
            menu.addItem(.separator())
            let edge = activeEffectiveEdge ?? configuration.preferredEdge
            if !edge.isHorizontal {
                let title = isExpandedList ? "Compact Card View" : "Browse Individual Items"
                menu.addItem(makeActionMenuItem(title: title, action: #selector(expandToggleTapped(_:))))
            }
            let hasStack = currentEntries.contains { $0.isStack }
            let groupTitle = hasStack ? "Ungroup All Stacks" : "Group All into Stack"
            menu.addItem(makeActionMenuItem(title: groupTitle, action: #selector(groupToggleTapped(_:))))
        }

        if !currentItems.isEmpty {
            menu.addItem(.separator())
            menu.addItem(makeActionMenuItem(title: "Clear Shelf", action: #selector(clearTapped(_:))))
        }

        menu.addItem(makeActionMenuItem(title: "Hide Shelf", action: #selector(closeTapped(_:))))

        let location = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: location, in: sender)
    }

    func makeActionMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc func quickLookAllTapped(_ sender: Any?) {
        previewFiles(currentItems.map(\.fileURL))
    }

    @objc func copyAllTapped(_ sender: Any?) {
        _ = copyFilesToPasteboard(currentItems.map(\.fileURL))
    }

    @objc func shareAllTapped(_ sender: Any?) {
        guard let anchor = moreButton ?? backdropView else { return }
        shareFiles(currentItems.map(\.fileURL), relativeTo: anchor)
    }

    @objc func revealAllTapped(_ sender: Any?) {
        revealFilesInFinder(currentItems.map(\.fileURL))
    }

    @objc func groupToggleTapped(_ sender: Any?) {
        if currentEntries.contains(where: { $0.isStack }) {
            onUngroupAll?()
        } else {
            onGroupAll?()
        }
    }

    @objc func clearTapped(_ sender: Any?) {
        onClearAll?()
    }

    // MARK: - Geometry Conversions

    static func shelfRect(_ rect: NSRect) -> ShelfRect {
        ShelfRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    static func nsRect(_ rect: ShelfRect) -> NSRect {
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
}
