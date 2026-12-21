import AppKit
import DieuthynoCore
import SwiftUI

@MainActor
public final class StatusBarController: NSObject {
    private let registry: UtilityRegistry
    private let preferences: AppPreferences
    private let launchAtLogin: LaunchAtLoginManager
    private let updateManager: AppUpdateManager
    private let onOpenSettings: (_ utilityID: String?) -> Void
    private let onQuit: () -> Void

    private struct RenderedButtonState: Equatable {
        enum BadgeKind: Equatable {
            case none
            case orange
            case accent
        }

        let symbolName: String
        let imageKey: String?
        let title: String?
        let alphaValue: CGFloat
        let badge: BadgeKind
        let toolTip: String
    }

    private let statusItem: NSStatusItem
    private var statusBadgeView: NSView?
    private var lastMainButtonState: RenderedButtonState?
    private var panel: UtilityBarPanel?
    private var hostingView: NSHostingView<UtilityBarView>?
    private let hubSession = HubPanelSessionState()

    private var pinnedStatusItems: [String: NSStatusItem] = [:]
    private var pinnedBadgeViews: [String: NSView] = [:]
    private var lastPinnedButtonStates: [String: RenderedButtonState] = [:]
    private var pinnedPopoverPanel: UtilityBarPanel?
    private var pinnedPopoverHostingView: NSHostingView<PinnedUtilityPopoverView>?
    private var activePinnedUtilityID: String?
    private var lastPinnedAnchorRect: NSRect?
    private var lastPinnedContentSize: CGSize = CGSize(width: 288, height: 180)

    private nonisolated(unsafe) var globalClickMonitor: Any?
    private nonisolated(unsafe) var localKeyMonitor: Any?
    private nonisolated(unsafe) var dismissNotificationObserver: NSObjectProtocol?
    private var lastAnchorRect: NSRect?
    private var lastContentSize: CGSize = CGSize(width: 140, height: 76)

    public var isPanelVisible: Bool {
        panel?.isVisible == true
    }

    public var isPinnedPopoverVisible: Bool {
        pinnedPopoverPanel?.isVisible == true
    }

    public var isBoringNotchRunning: Bool = false {
        didSet {
            guard isBoringNotchRunning != oldValue else { return }
            updateStatusIcon()
        }
    }

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        super.init()
        configureStatusButton()
        installDismissNotificationObserver()
        updateStatusIcon()
    }

    deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
        if let dismissNotificationObserver {
            NotificationCenter.default.removeObserver(dismissNotificationObserver)
        }
    }

    public func cleanup() {
        dismissAllPopovers()
        for (_, item) in pinnedStatusItems {
            NSStatusBar.system.removeStatusItem(item)
        }
        pinnedStatusItems.removeAll()
        pinnedBadgeViews.removeAll()
        lastPinnedButtonStates.removeAll()
        lastMainButtonState = nil
        if let dismissNotificationObserver {
            NotificationCenter.default.removeObserver(dismissNotificationObserver)
            self.dismissNotificationObserver = nil
        }
    }

    public func updateStatusIcon() {
        let shouldHideMainIcon = DieuthynoBridgePolicy.shouldHideMenuBarIcon(
            hideWhenBoringNotchRunning: preferences.hideMenuBarIconWhenBoringNotchRunning,
            isBoringNotchRunning: isBoringNotchRunning
        )
        statusItem.isVisible = !shouldHideMainIcon

        guard let button = statusItem.button else {
            syncPinnedStatusItems()
            return
        }

        let symbolName = isPanelVisible
            ? preferences.menuBarIcon.activeSymbolName
            : preferences.menuBarIcon.symbolName

        // Dim subtly when all utilities are turned off and nothing needs attention.
        let allDisabled = !registry.needsAttention && registry.activeUtilitiesCount == 0
        let alphaValue: CGFloat = (allDisabled && !isPanelVisible) ? 0.55 : 1.0

        // Render a subtle indicator dot without breaking SF Symbol template tinting.
        let badgeKind: RenderedButtonState.BadgeKind
        if registry.needsAttention {
            badgeKind = .orange
        } else if updateManager.hasUpdate && !updateManager.isBusy {
            badgeKind = .accent
        } else {
            badgeKind = .none
        }

        let toolTip: String
        if updateManager.hasUpdate, let shortSha = updateManager.latestRelease?.shortSha {
            toolTip = "\(registry.statusSummary) • Update available (\(shortSha))"
        } else {
            toolTip = registry.statusSummary
        }

        let desiredState = RenderedButtonState(
            symbolName: symbolName,
            imageKey: nil,
            title: nil,
            alphaValue: alphaValue,
            badge: badgeKind,
            toolTip: toolTip
        )

        if desiredState != lastMainButtonState {
            if desiredState.symbolName != lastMainButtonState?.symbolName {
                let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "dieuthyno")?
                    .withSymbolConfiguration(config) {
                    image.isTemplate = true
                    button.image = image
                }
            }
            if desiredState.alphaValue != lastMainButtonState?.alphaValue {
                button.alphaValue = alphaValue
            }
            if desiredState.badge != lastMainButtonState?.badge {
                let badgeColor: NSColor? = switch badgeKind {
                case .none: nil
                case .orange: .systemOrange
                case .accent: .controlAccentColor
                }
                updateStatusBadge(on: button, color: badgeColor)
            }
            if desiredState.toolTip != lastMainButtonState?.toolTip {
                button.toolTip = toolTip
            }
            lastMainButtonState = desiredState
        }

        syncPinnedStatusItems()
    }

    private func updateStatusBadge(on button: NSStatusBarButton, color: NSColor?) {
        guard let color else {
            statusBadgeView?.isHidden = true
            return
        }

        let badge: NSView
        if let existing = statusBadgeView {
            badge = existing
        } else {
            let dot = makeBadgeDot(on: button)
            statusBadgeView = dot
            badge = dot
        }

        badge.layer?.backgroundColor = color.cgColor
        badge.isHidden = false
    }

    private func makeBadgeDot(on button: NSStatusBarButton) -> NSView {
        let dot = NSView(frame: .zero)
        dot.wantsLayer = true
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer?.cornerRadius = 2.75
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 5.5),
            dot.heightAnchor.constraint(equalToConstant: 5.5),
            dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
            dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3)
        ])
        return dot
    }

    // MARK: - Pinned Utility Status Items

    private func syncPinnedStatusItems() {
        let registeredIDs = registry.entries.map(\.id)
        let desiredIDs = preferences.pinningState.effectivePinnedIDs(registeredIDs: registeredIDs)
        let desiredSet = Set(desiredIDs)

        for existingID in Array(pinnedStatusItems.keys) where !desiredSet.contains(existingID) {
            if let item = pinnedStatusItems.removeValue(forKey: existingID) {
                NSStatusBar.system.removeStatusItem(item)
            }
            pinnedBadgeViews.removeValue(forKey: existingID)?.removeFromSuperview()
            lastPinnedButtonStates.removeValue(forKey: existingID)
            if activePinnedUtilityID == existingID {
                dismissPinnedPopoverOnly()
                if !isPanelVisible {
                    removeDismissMonitors()
                }
            }
        }

        for utilityID in desiredIDs {
            guard let utility = registry.utility(withID: utilityID) else { continue }
            let item: NSStatusItem
            if let existing = pinnedStatusItems[utilityID] {
                item = existing
            } else {
                let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                // A stable name makes macOS remember where the user dragged this item. Without it
                // macOS names items by creation order ("Item-N"), so pinned items can swap places
                // or land behind the Menu Bar Hider divider after a relaunch.
                created.autosaveName = Self.pinnedAutosaveName(for: utilityID)
                // A pinned utility is always meant to show, even if macOS saved it as hidden.
                created.isVisible = true
                if let button = created.button {
                    button.target = self
                    button.action = #selector(handlePinnedStatusButtonClick(_:))
                    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    button.identifier = NSUserInterfaceItemIdentifier(utilityID)
                }
                pinnedStatusItems[utilityID] = created
                item = created
            }
            updatePinnedButton(for: utility, item: item)
        }
    }

    static func pinnedAutosaveName(for utilityID: String) -> String {
        "dieuthyno.pinned.\(utilityID)"
    }

    /// Targeted single-utility refresh for high-frequency live ticks (e.g. telemetry/speedtest)
    /// without re-evaluating all 25 utilities or the main status item tooltip.
    public func updatePinnedStatusItem(for utilityID: String) {
        guard let item = pinnedStatusItems[utilityID],
              let utility = registry.utility(withID: utilityID)
        else {
            return
        }
        updatePinnedButton(for: utility, item: item)
    }

    private func updatePinnedButton(for utility: any DieuthynoUtility, item: NSStatusItem) {
        guard let button = item.button else { return }

        let symbolName = utility.menuBarSymbolName
        let customImage = utility.menuBarImage
        let customImageKey = customImage != nil ? utility.menuBarImageKey : nil
        let normalizedTitle = utility.menuBarTitle.flatMap { $0.isEmpty ? nil : $0 }
        let isSelected = activePinnedUtilityID == utility.id && isPinnedPopoverVisible
        let isDimmed = !utility.isEnabled && !utility.healthState.needsAttention && !isSelected
        let alphaValue: CGFloat = isDimmed ? 0.55 : 1.0
        let badge: RenderedButtonState.BadgeKind = utility.healthState.needsAttention ? .orange : .none
        let toolTip = "\(utility.descriptor.name) — \(utility.healthState.statusLabel)"

        let desiredState = RenderedButtonState(
            symbolName: symbolName,
            imageKey: customImageKey,
            title: normalizedTitle,
            alphaValue: alphaValue,
            badge: badge,
            toolTip: toolTip
        )
        let previousState = lastPinnedButtonStates[utility.id]
        guard desiredState != previousState else { return }

        if desiredState.symbolName != previousState?.symbolName
            || desiredState.imageKey != previousState?.imageKey
        {
            if let customImage {
                customImage.isTemplate = true
                customImage.accessibilityDescription = utility.descriptor.name
                button.image = customImage
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                if let image = NSImage(
                    systemSymbolName: symbolName,
                    accessibilityDescription: utility.descriptor.name
                )?.withSymbolConfiguration(config) {
                    image.isTemplate = true
                    button.image = image
                }
            }
        }

        if desiredState.title != previousState?.title {
            if let title = normalizedTitle {
                button.imagePosition = .imageLeading
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                button.attributedTitle = NSAttributedString(
                    string: " \(title)",
                    attributes: [.font: font]
                )
            } else {
                button.attributedTitle = NSAttributedString(string: "")
                button.title = ""
                button.imagePosition = .imageOnly
            }
        }

        if desiredState.alphaValue != previousState?.alphaValue {
            button.alphaValue = alphaValue
        }

        if desiredState.badge != previousState?.badge {
            if badge == .orange {
                let dot = pinnedBadgeViews[utility.id] ?? {
                    let created = makeBadgeDot(on: button)
                    pinnedBadgeViews[utility.id] = created
                    return created
                }()
                dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
                dot.isHidden = false
            } else {
                pinnedBadgeViews[utility.id]?.isHidden = true
            }
        }

        if desiredState.toolTip != previousState?.toolTip {
            button.toolTip = toolTip
        }

        lastPinnedButtonStates[utility.id] = desiredState
    }

    @objc private func handlePinnedStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let utilityID = sender.identifier?.rawValue,
              let utility = registry.utility(withID: utilityID)
        else { return }

        guard let event = NSApp.currentEvent else {
            togglePinnedPopover(for: utilityID)
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            dismissAllPopovers()
            showPinnedContextMenu(for: utility, from: sender)
            return
        }

        let optionPressed = event.modifierFlags.contains(.option)
        if optionPressed {
            if utility.prefersDirectTileAction {
                togglePinnedPopover(for: utilityID)
            } else {
                utility.toggle()
                if utility.healthState.needsAttention {
                    showPinnedPopover(for: utilityID)
                }
            }
            return
        }

        if utility.prefersDirectTileAction {
            dismissAllPopovers()
            utility.performDirectAction()
        } else {
            togglePinnedPopover(for: utilityID)
        }
    }

    private func showPinnedContextMenu(for utility: any DieuthynoUtility, from button: NSStatusBarButton) {
        let menu = NSMenu()

        let header = NSMenuItem(title: utility.descriptor.name, action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.image = menuSymbol(utility.descriptor.symbolName)
        menu.addItem(header)
        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: utility.isEnabled ? "Turn Off" : "Turn On",
            action: #selector(handleQuickToggleMenuItem(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.representedObject = utility.id
        toggleItem.image = menuSymbol("power")
        menu.addItem(toggleItem)

        let controlsItem = NSMenuItem(
            title: "Open Controls",
            action: #selector(handleOpenPinnedControlsMenuItem(_:)),
            keyEquivalent: ""
        )
        controlsItem.target = self
        controlsItem.representedObject = utility.id
        controlsItem.image = menuSymbol("slider.horizontal.3")
        menu.addItem(controlsItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleUtilitySettingsMenuItem(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        settingsItem.representedObject = utility.id
        settingsItem.image = menuSymbol("gearshape")
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let unpinItem = NSMenuItem(
            title: "Hide from Menu Bar",
            action: #selector(handleUnpinUtilityMenuItem(_:)),
            keyEquivalent: ""
        )
        unpinItem.target = self
        unpinItem.representedObject = utility.id
        unpinItem.image = menuSymbol("pin.slash")
        menu.addItem(unpinItem)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    @objc private func handleOpenPinnedControlsMenuItem(_ sender: NSMenuItem) {
        guard let utilityID = sender.representedObject as? String else { return }
        showPinnedPopover(for: utilityID)
    }

    @objc private func handleUtilitySettingsMenuItem(_ sender: NSMenuItem) {
        guard let utilityID = sender.representedObject as? String else { return }
        dismissAllPopovers()
        onOpenSettings(utilityID)
    }

    @objc private func handleUnpinUtilityMenuItem(_ sender: NSMenuItem) {
        guard let utilityID = sender.representedObject as? String else { return }
        preferences.setUtilityPinned(false, id: utilityID)
    }

    public func togglePinnedPopover(for utilityID: String) {
        if isPinnedPopoverVisible && activePinnedUtilityID == utilityID {
            dismissPinnedPopover()
        } else {
            showPinnedPopover(for: utilityID)
        }
    }

    public func showPinnedPopover(for utilityID: String) {
        guard registry.utility(withID: utilityID) != nil else { return }
        dismissMainHubPanelOnly()
        registry.refreshAllPermissions()

        activePinnedUtilityID = utilityID

        let rootView = PinnedUtilityPopoverView(
            registry: registry,
            preferences: preferences,
            utilityID: utilityID,
            onOpenSettings: { [weak self] id in
                self?.dismissAllPopovers()
                self?.onOpenSettings(id)
            },
            onContentSizeChange: { [weak self] newSize in
                self?.handlePinnedContentSizeChange(newSize)
            }
        )

        if let existingHosting = pinnedPopoverHostingView {
            existingHosting.rootView = rootView
        } else {
            let hosting = NSHostingView(rootView: rootView)
            let newPanel = UtilityBarPanel(
                contentRect: NSRect(origin: .zero, size: lastPinnedContentSize)
            )
            newPanel.contentView = hosting
            pinnedPopoverHostingView = hosting
            pinnedPopoverPanel = newPanel
        }

        guard let popoverPanel = pinnedPopoverPanel, let hosting = pinnedPopoverHostingView else { return }

        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        if fitted.width > 0 && fitted.height > 0 {
            lastPinnedContentSize = fitted
        }

        positionPinnedPanel(popoverPanel, forUtilityID: utilityID, contentSize: lastPinnedContentSize)
        popoverPanel.orderFrontRegardless()
        popoverPanel.makeKey()
        installDismissMonitors()
        updateStatusIcon()
    }

    public func dismissPinnedPopover() {
        pinnedPopoverPanel?.orderOut(nil)
        activePinnedUtilityID = nil
        if !isPanelVisible {
            removeDismissMonitors()
        }
        updateStatusIcon()
    }

    public func dismissAllPopovers() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        hubSession.resetTransientState()
        registry.selectedUtilityID = nil
        pinnedPopoverPanel?.orderOut(nil)
        activePinnedUtilityID = nil
        updateStatusIcon()
    }

    // MARK: - Main Hub Panel

    public func showPanel(autoSelectAttentionUtility: Bool = false) {
        dismissPinnedPopoverOnly()
        registry.refreshAllPermissions()

        if autoSelectAttentionUtility,
           registry.selectedUtilityID == nil,
           let attention = registry.utilities.first(where: { $0.healthState.needsAttention }) {
            registry.selectedUtilityID = attention.id
        }

        ensurePanelExists()
        guard let panel, let hostingView else { return }

        hostingView.layoutSubtreeIfNeeded()
        let fitted = hostingView.fittingSize
        if fitted.width > 0 && fitted.height > 0 {
            lastContentSize = fitted
        }

        positionPanel(panel, forContentSize: lastContentSize)
        panel.orderFrontRegardless()
        panel.makeKey()
        installDismissMonitors()
        updateStatusIcon()
    }

    public func showUtility(_ utilityID: String) {
        guard registry.utility(withID: utilityID) != nil else {
            showPanel(autoSelectAttentionUtility: false)
            return
        }
        if preferences.isUtilityEffectivelyPinned(utilityID) {
            showPinnedPopover(for: utilityID)
        } else {
            registry.selectedUtilityID = utilityID
            showPanel(autoSelectAttentionUtility: false)
        }
    }

    public func dismissPanel() {
        dismissAllPopovers()
    }

    public func togglePanel() {
        if isPanelVisible {
            dismissPanel()
        } else {
            showPanel(autoSelectAttentionUtility: false)
        }
    }

    /// Opens the hub ready for typing, or closes it when already open.
    public func togglePanelFromShortcut() {
        if isPanelVisible {
            dismissPanel()
            return
        }
        showPanel(autoSelectAttentionUtility: false)
        // Wait for the panel to be on screen and key before moving focus into the search field.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPanelVisible else { return }
            self.hubSession.requestSearchFocus()
        }
    }

    /// Arrow keys move the hub highlight; Return opens it (Option-Return does the alternate action).
    /// Returns `false` for keys the search field or system should handle.
    private func handleHubNavigationKey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isComposingText: Bool
    ) -> Bool {
        guard registry.selectedUtilityID == nil,
              !isComposingText,
              modifiers.isDisjoint(with: [.command, .control, .shift])
        else { return false }

        let content = HubContent(registry: registry, preferences: preferences, session: hubSession)
        let optionPressed = modifiers.contains(.option)

        if keyCode == 36 || keyCode == 76 { // Return, keypad Enter
            guard let id = hubSession.highlightedUtilityID, content.visibleIDs.contains(id) else {
                return false
            }
            hubSession.requestActivation(optionPressed: optionPressed)
            return true
        }

        guard !optionPressed else { return false }
        let direction: HubNavigationDirection
        switch keyCode {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: return false
        }
        // While searching, results are a single column and left/right move the text cursor.
        if content.isSearching, direction == .left || direction == .right {
            return false
        }
        hubSession.highlightedUtilityID = HubGridNavigator.next(
            from: hubSession.highlightedUtilityID,
            direction: direction,
            sections: content.navigationSections,
            columns: content.isSearching ? 1 : HubContent.columnCount
        )
        return true
    }

    private func dismissMainHubPanelOnly() {
        panel?.orderOut(nil)
        hubSession.resetTransientState()
        registry.selectedUtilityID = nil
    }

    private func dismissPinnedPopoverOnly() {
        pinnedPopoverPanel?.orderOut(nil)
        activePinnedUtilityID = nil
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func installDismissNotificationObserver() {
        dismissNotificationObserver = NotificationCenter.default.addObserver(
            forName: .dieuthynoRequestDismissPopover,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissAllPopovers()
            }
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            dismissAllPopovers()
            showContextMenu(from: sender)
        } else {
            togglePanel()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let header = NSMenuItem(title: "dieuthyno", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let orderedUtilities = preferences
            .orderedHubEntries(from: registry.entries, includeHidden: true)
            .map(\.utility)
        let enabledUtilities = orderedUtilities.filter {
            $0.isEnabled && !preferences.isUtilityHiddenInHub($0.id)
        }
        let disabledUtilities = orderedUtilities.filter {
            !$0.isEnabled || preferences.isUtilityHiddenInHub($0.id)
        }

        for utility in enabledUtilities {
            menu.addItem(makeQuickToggleMenuItem(for: utility))
        }

        if !disabledUtilities.isEmpty {
            if !enabledUtilities.isEmpty {
                menu.addItem(.separator())
            }
            let disabledParent = NSMenuItem(title: "Disabled Utilities", action: nil, keyEquivalent: "")
            let disabledMenu = NSMenu(title: "Disabled Utilities")
            for utility in disabledUtilities {
                disabledMenu.addItem(makeQuickToggleMenuItem(for: utility))
            }
            disabledParent.submenu = disabledMenu
            menu.addItem(disabledParent)
        }

        menu.addItem(.separator())

        let openBarItem = NSMenuItem(
            title: "Open Utility Bar",
            action: #selector(handleOpenBarMenuItem),
            keyEquivalent: ""
        )
        openBarItem.target = self
        openBarItem.image = menuSymbol("square.grid.2x2")
        menu.addItem(openBarItem)

        menu.addItem(makeUpdateMenuItem())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleSettingsMenuItem),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.image = menuSymbol("gearshape")
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit dieuthyno",
            action: #selector(handleQuitMenuItem),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.image = menuSymbol("power")
        menu.addItem(quitItem)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    private func makeQuickToggleMenuItem(for utility: any DieuthynoUtility) -> NSMenuItem {
        let item = NSMenuItem(
            title: utility.descriptor.name,
            action: #selector(handleQuickToggleMenuItem(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = utility.id
        item.state = utility.isEnabled ? .on : .off
        item.image = menuSymbol(utility.descriptor.symbolName)
        return item
    }

    private func menuSymbol(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func makeUpdateMenuItem() -> NSMenuItem {
        switch updateManager.status {
        case .updateAvailable:
            let shortSha = updateManager.latestRelease?.shortSha ?? "latest"
            let item = NSMenuItem(
                title: "Install Update (\(shortSha))…",
                action: #selector(handleInstallUpdateMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            item.image = menuSymbol("arrow.down.circle")
            return item

        case .downloading(let progress):
            let percent = Int((progress * 100).rounded())
            let item = NSMenuItem(
                title: "Downloading Update (\(percent)%)…",
                action: #selector(handleOpenBarMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            item.image = menuSymbol("arrow.down.circle")
            return item

        case .installing:
            let item = NSMenuItem(title: "Installing Update…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.image = menuSymbol("arrow.triangle.2.circlepath")
            return item

        case .checking:
            let item = NSMenuItem(title: "Checking for Updates…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.image = menuSymbol("arrow.clockwise")
            return item

        case .idle, .upToDate, .failed:
            let item = NSMenuItem(
                title: "Check for Updates…",
                action: #selector(handleCheckForUpdatesMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            item.image = menuSymbol("arrow.triangle.2.circlepath")
            return item
        }
    }

    @objc private func handleQuickToggleMenuItem(_ sender: NSMenuItem) {
        guard let utilityID = sender.representedObject as? String,
              let utility = registry.utility(withID: utilityID)
        else { return }
        utility.toggle()
        if utility.healthState.needsAttention {
            registry.selectedUtilityID = utility.id
            showPanel(autoSelectAttentionUtility: false)
        }
    }

    @objc private func handleOpenBarMenuItem() {
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleCheckForUpdatesMenuItem() {
        updateManager.checkForUpdates(userInitiated: true)
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleInstallUpdateMenuItem() {
        updateManager.downloadAndInstallUpdate()
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleSettingsMenuItem() {
        onOpenSettings(nil)
    }

    @objc private func handleQuitMenuItem() {
        onQuit()
    }

    private func ensurePanelExists() {
        guard panel == nil else { return }

        let rootView = UtilityBarView(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            session: hubSession,
            onOpenSettings: { [weak self] utilityID in
                self?.dismissAllPopovers()
                self?.onOpenSettings(utilityID)
            },
            onRequestDismiss: { [weak self] in
                self?.dismissAllPopovers()
            },
            onQuit: { [weak self] in
                self?.dismissAllPopovers()
                self?.onQuit()
            },
            onContentSizeChange: { [weak self] newSize in
                self?.handleContentSizeChange(newSize)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        let newPanel = UtilityBarPanel(
            contentRect: NSRect(origin: .zero, size: lastContentSize)
        )
        newPanel.contentView = hosting

        self.hostingView = hosting
        self.panel = newPanel
    }

    private func handleContentSizeChange(_ newSize: CGSize) {
        let rounded = CGSize(width: ceil(newSize.width), height: ceil(newSize.height))
        guard abs(rounded.width - lastContentSize.width) > 0.5
            || abs(rounded.height - lastContentSize.height) > 0.5
        else { return }

        lastContentSize = rounded
        guard let panel, panel.isVisible else { return }
        positionPanel(panel, forContentSize: rounded)
        panel.invalidateShadow()
    }

    private func handlePinnedContentSizeChange(_ newSize: CGSize) {
        let rounded = CGSize(width: ceil(newSize.width), height: ceil(newSize.height))
        guard abs(rounded.width - lastPinnedContentSize.width) > 0.5
            || abs(rounded.height - lastPinnedContentSize.height) > 0.5
        else { return }

        lastPinnedContentSize = rounded
        guard let popoverPanel = pinnedPopoverPanel,
              popoverPanel.isVisible,
              let utilityID = activePinnedUtilityID
        else { return }
        positionPinnedPanel(popoverPanel, forUtilityID: utilityID, contentSize: rounded)
        popoverPanel.invalidateShadow()
    }

    private func positionPanel(_ panel: NSPanel, forContentSize size: CGSize) {
        let anchorRect = currentStatusButtonScreenRect(for: statusItem) ?? lastAnchorRect
        if let anchorRect {
            lastAnchorRect = anchorRect
        }
        positionPanel(panel, below: anchorRect, contentSize: size)
    }

    private func positionPinnedPanel(_ panel: NSPanel, forUtilityID utilityID: String, contentSize size: CGSize) {
        let item = pinnedStatusItems[utilityID]
        let anchorRect = item.flatMap { currentStatusButtonScreenRect(for: $0) }
            ?? lastPinnedAnchorRect
            ?? currentStatusButtonScreenRect(for: statusItem)
        if let anchorRect {
            lastPinnedAnchorRect = anchorRect
        }
        positionPanel(panel, below: anchorRect, contentSize: size)
    }

    private func positionPanel(_ panel: NSPanel, below anchorRect: NSRect?, contentSize size: CGSize) {
        let targetScreen = anchorRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        } ?? NSScreen.main ?? NSScreen.screens.first

        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 8
        let gapBelowMenuBar: CGFloat = 6

        // Never let a panel grow tall enough to push up over the menu bar.
        let maxHeight = max(0, visibleFrame.height - margin * 2 - gapBelowMenuBar)
        let fitted = CGSize(width: size.width, height: min(size.height, maxHeight))

        let topY: CGFloat
        let desiredMidX: CGFloat
        if let anchorRect {
            topY = anchorRect.minY - gapBelowMenuBar
            desiredMidX = anchorRect.midX
        } else {
            topY = visibleFrame.maxY - gapBelowMenuBar
            desiredMidX = visibleFrame.maxX - fitted.width / 2 - margin
        }

        var originX = desiredMidX - fitted.width / 2
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - fitted.width - margin)
        originX = min(max(originX, minX), maxX)

        var originY = topY - fitted.height
        if originY < visibleFrame.minY + margin {
            originY = visibleFrame.minY + margin
        }

        let frame = NSRect(x: round(originX), y: round(originY), width: fitted.width, height: fitted.height)
        panel.setFrame(frame, display: true)
    }

    private func currentStatusButtonScreenRect(for item: NSStatusItem) -> NSRect? {
        guard let button = item.button, let buttonWindow = button.window else {
            return nil
        }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func isPointOnAnyStatusItem(_ point: NSPoint) -> Bool {
        if let mainRect = currentStatusButtonScreenRect(for: statusItem), mainRect.contains(point) {
            return true
        }
        for (_, item) in pinnedStatusItems {
            if let rect = currentStatusButtonScreenRect(for: item), rect.contains(point) {
                return true
            }
        }
        return false
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible || self.isPinnedPopoverVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if let panel = self.panel, panel.isVisible, panel.frame.contains(mouseLocation) {
                    return
                }
                if let popover = self.pinnedPopoverPanel, popover.isVisible, popover.frame.contains(mouseLocation) {
                    return
                }
                if self.isPointOnAnyStatusItem(mouseLocation) {
                    return
                }
                self.dismissAllPopovers()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            // Only act on keys destined for our own panels; leave events for NSMenu popups,
            // Settings, alerts, etc. untouched.
            guard let eventWindow = event.window else { return event }
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let character = event.charactersIgnoringModifiers?.lowercased()
            // Input methods need arrows and Return while composing text in the search field.
            let isComposingText = MainActor.assumeIsolated {
                (eventWindow.firstResponder as? NSTextView)?.hasMarkedText() ?? false
            }

            // Return only a Bool from the main-actor hop so the non-Sendable NSEvent never crosses it.
            let handled: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                let isHubWindow = eventWindow === self.panel && self.isPanelVisible
                let isPinnedWindow = eventWindow === self.pinnedPopoverPanel && self.isPinnedPopoverVisible

                if keyCode == 53 { // Escape
                    if isHubWindow {
                        if self.registry.selectedUtilityID != nil {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                self.registry.selectedUtilityID = nil
                            }
                        } else if !self.hubSession.searchText.isEmpty {
                            self.hubSession.searchText = ""
                        } else {
                            self.dismissAllPopovers()
                        }
                        return true
                    }
                    if isPinnedWindow {
                        self.dismissAllPopovers()
                        return true
                    }
                    return false
                }

                if isHubWindow,
                   self.registry.selectedUtilityID == nil,
                   modifiers.contains(.command),
                   !modifiers.contains(.control),
                   !modifiers.contains(.option),
                   character == "f" {
                    self.hubSession.requestSearchFocus()
                    return true
                }

                if isHubWindow {
                    return self.handleHubNavigationKey(
                        keyCode: keyCode,
                        modifiers: modifiers,
                        isComposingText: isComposingText
                    )
                }

                return false
            }
            return handled ? nil : event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}
