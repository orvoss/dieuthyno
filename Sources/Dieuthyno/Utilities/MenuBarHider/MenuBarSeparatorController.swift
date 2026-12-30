import AppKit
import Foundation
import DieuthynoCore

/// Manages the Menu Bar Hider `NSStatusItem` toggle and divider spacer items, hover-to-expand
/// tracking, auto-rehide timer, and click-outside dismissal monitor.
@MainActor
public final class MenuBarSeparatorController: NSObject {
    private static let toggleAutosaveName = "dieuthyno.menuBarHider.toggle"
    private static let hiddenDividerAutosaveName = "dieuthyno.menuBarHider.hiddenDivider"
    private static let alwaysHiddenDividerAutosaveName = "dieuthyno.menuBarHider.alwaysHiddenDivider"

    private static let toggleItemLength: CGFloat = 20
    private static let hoverExpandDebounceMs: UInt64 = 180
    /// Time for macOS to place a new status item before another is added or its position is read.
    private static let itemSettleMs: UInt64 = 600
    private static let hiddenDividerImage: NSImage = makeDividerImage(isAlwaysHidden: false)
    private static let alwaysHiddenDividerImage: NSImage = makeDividerImage(isAlwaysHidden: true)

    public var onToggleHidden: (() -> Void)?
    public var onToggleAll: (() -> Void)?
    public var onHoverExpand: (() -> Void)?
    public var onAutoRehideDue: (() -> Void)?
    public var onClickOutside: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var shouldIgnoreOutsideClick: ((NSPoint) -> Bool)?
    /// Called when the current state must be applied again: the status items have been placed,
    /// or the displays changed and the spacer width with them.
    public var onNeedsReapply: (() -> Void)?

    private var toggleItem: NSStatusItem?
    private var hiddenDividerItem: NSStatusItem?
    private var alwaysHiddenDividerItem: NSStatusItem?
    private var hoverTrackingView: ToggleHoverTrackingView?

    private var currentState: MenuBarRevealState = .collapsed
    private var currentConfiguration: MenuBarHiderConfiguration = MenuBarHiderConfiguration()

    private nonisolated(unsafe) var hoverExpandTask: Task<Void, Never>?
    private nonisolated(unsafe) var autoRehideTask: Task<Void, Never>?
    private nonisolated(unsafe) var globalClickMonitor: Any?
    private nonisolated(unsafe) var itemSetupTask: Task<Void, Never>?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    private var areItemsSettled: Bool = false

    public var toggleButtonScreenRect: NSRect? {
        guard let button = toggleItem?.button, let buttonWindow = button.window else {
            return nil
        }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// `true` while the pointer is in the menu bar / floating bar, or the user is holding `⌘` or dragging.
    public var isUserInteractingWithMenuBar: Bool {
        let mouseLocation = NSEvent.mouseLocation
        if Self.isPointInMenuBar(mouseLocation) {
            return true
        }
        if NSEvent.modifierFlags.contains(.command) || NSEvent.pressedMouseButtons != 0 {
            return true
        }
        if shouldIgnoreOutsideClick?(mouseLocation) == true {
            return true
        }
        return false
    }

    public override init() {
        super.init()
    }

    deinit {
        hoverExpandTask?.cancel()
        autoRehideTask?.cancel()
        itemSetupTask?.cancel()
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    /// Synchronizes status items, divider widths, auto-rehide timer, and click-outside monitor
    /// with the latest reveal state and configuration. Validates left-to-right divider X-order before
    /// widening the collapsed spacers so an out-of-order divider can never lock out controls.
    @discardableResult
    public func apply(
        state: MenuBarRevealState,
        configuration: MenuBarHiderConfiguration,
        autoRehideDeadline: Date?
    ) -> MenuBarDividerOrderStatus {
        currentState = state
        currentConfiguration = configuration

        guard configuration.isEnabled else {
            stop()
            return .valid
        }

        ensureToggleItem()
        installScreenObserver()
        guard areItemsSettled else {
            // Collapsing before macOS has placed the items could push the toggle itself out of the
            // menu bar, so stay open until their order can be checked.
            updateToggleItem(state: state, configuration: configuration)
            startItemSetupIfNeeded()
            return .valid
        }
        reconcileAlwaysHiddenDivider(enabled: configuration.useAlwaysHiddenSection)

        let orderStatus = validateCurrentDividerOrder(useAlwaysHiddenSection: configuration.useAlwaysHiddenSection)
        let effectiveState: MenuBarRevealState = (orderStatus == .hiddenDividerRightOfToggle && state == .collapsed)
            ? (configuration.useAlwaysHiddenSection ? .expandedAll : .expandedHidden)
            : state
        currentState = effectiveState

        updateToggleItem(state: effectiveState, configuration: configuration)

        let lengths = MenuBarHiderStateMachine.safeDividerLengths(
            for: effectiveState,
            useAlwaysHiddenSection: configuration.useAlwaysHiddenSection,
            orderStatus: orderStatus,
            collapsedLength: collapsedSpacerLength
        )

        if let hiddenDividerItem {
            updateDividerItem(
                hiddenDividerItem,
                length: CGFloat(lengths.hidden),
                isAlwaysHidden: false
            )
        }

        if let alwaysHiddenDividerItem, let alwaysHiddenLength = lengths.alwaysHidden {
            updateDividerItem(
                alwaysHiddenDividerItem,
                length: CGFloat(alwaysHiddenLength),
                isAlwaysHidden: true
            )
        }

        reconcileAutoRehideTask(deadline: orderStatus == .hiddenDividerRightOfToggle ? nil : autoRehideDeadline)
        reconcileClickOutsideMonitor(
            shouldMonitor: effectiveState.isExpanded
                && configuration.rehideOnClickOutside
                && orderStatus != .hiddenDividerRightOfToggle
        )
        return orderStatus
    }

    /// Removes all Menu Bar Hider status items and cancels active timers and monitors.
    public func stop() {
        cancelHoverExpandTask()
        cancelAutoRehideTask()
        removeClickOutsideMonitor()
        itemSetupTask?.cancel()
        itemSetupTask = nil
        areItemsSettled = false
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }

        hoverTrackingView?.removeFromSuperview()
        hoverTrackingView = nil

        if let alwaysHiddenDividerItem {
            NSStatusBar.system.removeStatusItem(alwaysHiddenDividerItem)
            self.alwaysHiddenDividerItem = nil
        }
        if let hiddenDividerItem {
            NSStatusBar.system.removeStatusItem(hiddenDividerItem)
            self.hiddenDividerItem = nil
        }
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
    }

    // MARK: - Status Item Lifecycle

    private var collapsedSpacerLength: Double {
        let limitsItemWidth: Bool
        if #available(macOS 27, *) {
            limitsItemWidth = true
        } else {
            limitsItemWidth = false
        }
        let screen = toggleItem?.button?.window?.screen ?? NSScreen.main
        return MenuBarHiderStateMachine.collapsedSpacerLength(
            screenWidth: screen.map { Double($0.frame.width) },
            limitsItemWidth: limitsItemWidth
        )
    }

    /// Adds the dividers one at a time. macOS inserts each new NSStatusItem to the LEFT of existing
    /// ones, but items created back to back can come up in the wrong order.
    private func startItemSetupIfNeeded() {
        guard itemSetupTask == nil else { return }
        itemSetupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.itemSettleMs))
            guard !Task.isCancelled else { return }
            self?.ensureHiddenDividerItem()
            try? await Task.sleep(for: .milliseconds(Self.itemSettleMs))
            guard !Task.isCancelled else { return }
            if self?.currentConfiguration.useAlwaysHiddenSection == true {
                self?.reconcileAlwaysHiddenDivider(enabled: true)
                try? await Task.sleep(for: .milliseconds(Self.itemSettleMs))
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            self.itemSetupTask = nil
            self.areItemsSettled = true
            self.onNeedsReapply?()
        }
    }

    private func installScreenObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.areItemsSettled else { return }
                self.onNeedsReapply?()
            }
        }
    }

    private func ensureToggleItem() {
        if toggleItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: Self.toggleItemLength)
            item.autosaveName = Self.toggleAutosaveName
            if let button = item.button {
                button.target = self
                button.action = #selector(handleToggleButtonClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                installHoverTrackingView(on: button)
            }
            toggleItem = item
        }
    }

    private func ensureHiddenDividerItem() {
        if hiddenDividerItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: CGFloat(MenuBarHiderStateMachine.compactDividerLength))
            item.autosaveName = Self.hiddenDividerAutosaveName
            if let button = item.button {
                button.action = nil
                button.isEnabled = false
                button.appearsDisabled = false
            }
            hiddenDividerItem = item
        }
    }

    private func reconcileAlwaysHiddenDivider(enabled: Bool) {
        if enabled {
            guard alwaysHiddenDividerItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: CGFloat(MenuBarHiderStateMachine.compactDividerLength))
            item.autosaveName = Self.alwaysHiddenDividerAutosaveName
            if let button = item.button {
                button.action = nil
                button.isEnabled = false
                button.appearsDisabled = false
            }
            alwaysHiddenDividerItem = item
        } else if let existing = alwaysHiddenDividerItem {
            NSStatusBar.system.removeStatusItem(existing)
            alwaysHiddenDividerItem = nil
        }
    }

    private func validateCurrentDividerOrder(useAlwaysHiddenSection: Bool) -> MenuBarDividerOrderStatus {
        let referenceScreen = toggleItem?.button?.window?.screen
        let toggleMinX = Self.screenMinX(for: toggleItem, matchingScreen: referenceScreen)
        let hiddenMinX = Self.screenMinX(for: hiddenDividerItem, matchingScreen: referenceScreen)
        let alwaysHiddenMinX = useAlwaysHiddenSection
            ? Self.screenMinX(for: alwaysHiddenDividerItem, matchingScreen: referenceScreen)
            : nil

        return MenuBarHiderStateMachine.validateDividerOrder(
            toggleMinX: toggleMinX,
            hiddenDividerMinX: hiddenMinX,
            alwaysHiddenDividerMinX: alwaysHiddenMinX,
            useAlwaysHiddenSection: useAlwaysHiddenSection
        )
    }

    private static func screenMinX(for item: NSStatusItem?, matchingScreen: NSScreen?) -> Double? {
        guard let button = item?.button,
              let window = button.window,
              window.frame.width > 0
        else {
            return nil
        }
        if let matchingScreen, let itemScreen = window.screen, itemScreen !== matchingScreen {
            return nil
        }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return Double(rect.minX)
    }

    private func updateToggleItem(
        state: MenuBarRevealState,
        configuration: MenuBarHiderConfiguration
    ) {
        guard let item = toggleItem, let button = item.button else { return }
        item.length = Self.toggleItemLength

        let style = configuration.separatorStyle
        let symbolName = style.symbolName(isExpanded: state.isExpanded)
        let config = NSImage.SymbolConfiguration(
            pointSize: CGFloat(style.menuBarPointSize),
            weight: .semibold
        )

        if let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: "Toggle Hidden Menu Bar Icons"
        )?.withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
            button.title = ""
            button.imagePosition = .imageOnly
        } else {
            button.image = nil
            button.title = state.isExpanded ? style.expandedFallbackGlyph : style.collapsedFallbackGlyph
            button.imagePosition = .noImage
        }

        if configuration.useAlwaysHiddenSection {
            switch state {
            case .collapsed:
                button.toolTip = "Click to show hidden icons • Option-click to show all"
            case .expandedHidden:
                button.toolTip = "Click to hide icons • Option-click to show always-hidden"
            case .expandedAll:
                button.toolTip = "Click to hide all icons"
            }
        } else {
            button.toolTip = state.isExpanded
                ? "Click to hide menu bar icons"
                : "Click to show hidden menu bar icons"
        }

        if !configuration.expandOnHover {
            cancelHoverExpandTask()
        }
    }

    private func updateDividerItem(
        _ item: NSStatusItem,
        length: CGFloat,
        isAlwaysHidden: Bool
    ) {
        item.length = length
        guard let button = item.button else { return }

        let isCollapsedSpacer = length > CGFloat(MenuBarHiderStateMachine.compactDividerLength) + 1
        button.isEnabled = false
        button.appearsDisabled = false

        if isCollapsedSpacer {
            button.image = nil
            button.title = ""
            button.toolTip = nil
        } else {
            button.image = isAlwaysHidden ? Self.alwaysHiddenDividerImage : Self.hiddenDividerImage
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = isAlwaysHidden
                ? "Always-Hidden divider — hold ⌘ and drag rarely used icons to the left"
                : "Hidden divider — hold ⌘ and drag icons to the left to hide them"
        }
    }

    private static func makeDividerImage(isAlwaysHidden: Bool) -> NSImage {
        let size = NSSize(width: 10, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.withAlphaComponent(0.55).setFill()
            let x = floor((rect.width - 1.5) / 2)
            if isAlwaysHidden {
                let ys: [CGFloat] = [3.0, 8.25, 13.5]
                for y in ys {
                    let dot = NSRect(x: x, y: y, width: 1.5, height: 2.5)
                    NSBezierPath(roundedRect: dot, xRadius: 0.75, yRadius: 0.75).fill()
                }
            } else {
                let line = NSRect(x: x, y: 3, width: 1.5, height: 12)
                NSBezierPath(roundedRect: line, xRadius: 0.75, yRadius: 0.75).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Toggle Clicks & Context Menu

    @objc private func handleToggleButtonClick(_ sender: NSStatusBarButton) {
        cancelHoverExpandTask()

        guard let event = NSApp.currentEvent else {
            onToggleHidden?()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
            return
        }

        if event.modifierFlags.contains(.option) {
            if currentConfiguration.useAlwaysHiddenSection {
                onToggleAll?()
            } else {
                showContextMenu(from: sender)
            }
            return
        }

        onToggleHidden?()
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let toggleTitle = currentState.isExpanded ? "Hide Icons" : "Show Hidden Icons"
        let toggleMenuItem = NSMenuItem(
            title: toggleTitle,
            action: #selector(handleContextToggleHidden),
            keyEquivalent: ""
        )
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        if currentConfiguration.useAlwaysHiddenSection {
            let allTitle = currentState == .expandedAll ? "Hide All Icons" : "Show All Icons"
            let allMenuItem = NSMenuItem(
                title: allTitle,
                action: #selector(handleContextToggleAll),
                keyEquivalent: ""
            )
            allMenuItem.target = self
            menu.addItem(allMenuItem)
        }

        if onOpenSettings != nil {
            menu.addItem(.separator())
            let settingsItem = NSMenuItem(
                title: "Menu Bar Hider Settings…",
                action: #selector(handleContextOpenSettings),
                keyEquivalent: ""
            )
            settingsItem.target = self
            menu.addItem(settingsItem)
        }

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    @objc private func handleContextToggleHidden() {
        onToggleHidden?()
    }

    @objc private func handleContextToggleAll() {
        onToggleAll?()
    }

    @objc private func handleContextOpenSettings() {
        onOpenSettings?()
    }

    // MARK: - Hover Tracking

    private func installHoverTrackingView(on button: NSStatusBarButton) {
        hoverTrackingView?.removeFromSuperview()
        let view = ToggleHoverTrackingView(frame: button.bounds)
        view.autoresizingMask = [.width, .height]
        view.onMouseEntered = { [weak self] in
            self?.handleToggleMouseEntered()
        }
        view.onMouseExited = { [weak self] in
            self?.cancelHoverExpandTask()
        }
        button.addSubview(view)
        hoverTrackingView = view
    }

    private func handleToggleMouseEntered() {
        guard currentConfiguration.isEnabled,
              currentConfiguration.expandOnHover,
              currentState == .collapsed
        else { return }

        cancelHoverExpandTask()
        hoverExpandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.hoverExpandDebounceMs))
            guard !Task.isCancelled, let self else { return }
            self.hoverExpandTask = nil
            guard self.currentConfiguration.isEnabled,
                  self.currentConfiguration.expandOnHover,
                  self.currentState == .collapsed
            else { return }
            self.onHoverExpand?()
        }
    }

    private func cancelHoverExpandTask() {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
    }

    // MARK: - Auto-Rehide Timer

    private func reconcileAutoRehideTask(deadline: Date?) {
        cancelAutoRehideTask()
        guard let deadline else { return }

        let delaySeconds = max(0.05, deadline.timeIntervalSinceNow)
        autoRehideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self else { return }

            // Defer auto-rehide while the user is interacting with the menu bar,
            // holding ⌘ to rearrange icons, or actively dragging.
            while !Task.isCancelled && self.isUserInteractingWithMenuBar {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                if !self.isUserInteractingWithMenuBar {
                    // Brief grace period after leaving the menu bar / releasing ⌘.
                    try? await Task.sleep(for: .milliseconds(1_500))
                }
            }

            guard !Task.isCancelled else { return }
            self.autoRehideTask = nil
            self.onAutoRehideDue?()
        }
    }

    private func cancelAutoRehideTask() {
        autoRehideTask?.cancel()
        autoRehideTask = nil
    }

    // MARK: - Click-Outside Monitor

    private func reconcileClickOutsideMonitor(shouldMonitor: Bool) {
        if shouldMonitor {
            guard globalClickMonitor == nil else { return }
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.currentState.isExpanded,
                          self.currentConfiguration.rehideOnClickOutside
                    else { return }

                    if NSEvent.modifierFlags.contains(.command) {
                        return
                    }

                    let mouseLocation = NSEvent.mouseLocation
                    if Self.isPointInMenuBar(mouseLocation) {
                        return
                    }
                    if self.shouldIgnoreOutsideClick?(mouseLocation) == true {
                        return
                    }
                    self.onClickOutside?()
                }
            }
        } else {
            removeClickOutsideMonitor()
        }
    }

    private func removeClickOutsideMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    private static func isPointInMenuBar(_ point: NSPoint) -> Bool {
        for screen in NSScreen.screens {
            guard point.x >= screen.frame.minX && point.x <= screen.frame.maxX else { continue }
            let menuBarHeight = max(
                NSStatusBar.system.thickness,
                screen.safeAreaInsets.top,
                screen.frame.maxY - screen.visibleFrame.maxY
            )
            if point.y >= screen.frame.maxY - menuBarHeight && point.y <= screen.frame.maxY {
                return true
            }
        }
        return false
    }
}

/// Transparent click-through view attached to the toggle `NSStatusBarButton` to observe
/// mouse hover enter/exit events without interfering with clicks or `⌘`-dragging.
private final class ToggleHoverTrackingView: NSView {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?

    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }
}
