import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
private final class PromiseBatchTracker {
    let groupID = UUID()
    var itemIDs: Set<UUID> = []
}

@MainActor
@Observable
public final class FileShelfUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.fileShelf.configuration"
    private static let expirationCheckInterval: TimeInterval = 30.0
    private static let dragOutTempCleanupDelay: Duration = .seconds(60)

    public let descriptor = UtilityDescriptor(
        id: "file-shelf",
        name: "File Shelf",
        shortName: "File Shelf",
        subtitle: "Floating drag-and-drop staging space",
        symbolName: "tray.and.arrow.down.fill"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: FileShelfConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var isShelfVisible: Bool = false
    public private(set) var items: [ShelfItem] = []
    public private(set) var displayEntries: [ShelfDisplayEntry] = []
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<FileShelfConfiguration>
    @ObservationIgnored
    private let persistenceURL: URL
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private let stagingManager: FileShelfStagingManager
    @ObservationIgnored
    private let quickActionExecutor = FileShelfQuickActionExecutor()
    @ObservationIgnored
    private let dragMonitor: DragTriggerMonitor
    @ObservationIgnored
    private let windowController: FileShelfWindowController
    @ObservationIgnored
    private var store = FileShelfStore()
    /// Files shared with the notch shelf. Only non-managed local file references are mirrored; materialized
    /// temporary drops (promised files, images, web links, text snippets) stay private to this shelf.
    @ObservationIgnored
    private let sharedShelf: SharedShelfStore
    @ObservationIgnored
    private let sharedSourceID = SharedShelfSourceID.floatingShelf
    /// Standardized paths of the non-managed items last mirrored into `sharedShelf`.
    @ObservationIgnored
    private var mirroredPaths: Set<String> = []
    /// Set while applying changes that came *from* the shared store, so they are never mirrored back.
    @ObservationIgnored
    private var isSyncingFromSharedStore: Bool = false
    /// Set during `stop()` so tearing this shelf down never wipes files the notch shelf still shows.
    @ObservationIgnored
    private var suppressSharedShelfMirroring: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var sharedShelfObserver: NSObjectProtocol?
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var wasRevealedByDrag: Bool = false
    @ObservationIgnored
    private var pendingEmptyDismissTask: Task<Void, Never>?
    @ObservationIgnored
    private var missingFilesPruneTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var expirationTimer: Timer?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var prefersDirectTileAction: Bool {
        configuration.isEnabled && configuration.openShelfOnTileClick
    }

    public var stagedItemCount: Int {
        items.count
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if hotkeyRegistrationFailed {
            return .error("Shortcut unavailable")
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "File Shelf is off"
        }
        if stagedItemCount > 0 {
            let itemWord = stagedItemCount == 1 ? "item" : "items"
            if isShelfVisible {
                return "\(stagedItemCount) \(itemWord) staged · Shelf open"
            }
            return "\(stagedItemCount) \(itemWord) staged"
        }
        if isShelfVisible {
            return "Shelf open · Drop files to stage"
        }
        if let shortcut = configuration.toggleShortcut {
            return "Ready · \(shortcut.displayString) or drag to reveal"
        }
        return "Ready · Drag to reveal"
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled, stagedItemCount > 0 else { return nil }
        return "\(stagedItemCount)"
    }

    public var directActionLabel: String? {
        isEnabled ? (isShelfVisible ? "Hide" : "Show") : nil
    }

    public init(
        defaults: UserDefaults = .standard,
        persistenceURL: URL = FileShelfStore.defaultPersistenceURL(),
        stagingDirectoryURL: URL = FileShelfStore.defaultStagingDirectoryURL(),
        sharedShelf: SharedShelfStore? = nil
    ) {
        let configurationStore = CodableDefaultsStore<FileShelfConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "FileShelf"
        )
        let loaded = configurationStore.load(default: FileShelfConfiguration())
        self.configurationStore = configurationStore
        self.persistenceURL = persistenceURL
        self.sharedShelf = sharedShelf ?? .shared
        self.configuration = loaded
        self.stagingManager = FileShelfStagingManager(stagingDirectoryURL: stagingDirectoryURL)
        self.dragMonitor = DragTriggerMonitor(configuration: loaded)
        self.windowController = FileShelfWindowController(
            configuration: loaded,
            stagingManager: stagingManager,
            quickActionExecutor: quickActionExecutor
        )

        wireCallbacks()
    }

    deinit {
        expirationTimer?.invalidate()
        if let sharedShelfObserver {
            NotificationCenter.default.removeObserver(sharedShelfObserver)
        }
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        loadPersistedItemsIfEnabled()
        startSharedShelfSync()
        reconcileHotkey()
        reconcileDragMonitor()
        reconcileExpirationTimer()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        pendingEmptyDismissTask?.cancel()
        pendingEmptyDismissTask = nil
        missingFilesPruneTask?.cancel()
        missingFilesPruneTask = nil
        wasRevealedByDrag = false
        stopExpirationTimer()
        dragMonitor.stop()
        hotkeyManager.unregister()
        stopSharedShelfSync()

        if !configuration.persistAcrossRestarts {
            let plan = store.clearAll()
            stagingManager.deleteManagedTemporaryFiles(plan.managedTemporaryURLsToDelete)
            // Emptying this shelf on shutdown must not remove the files from the notch shelf.
            suppressSharedShelfMirroring = true
            syncStoreSnapshot(autoHideIfBecameEmpty: false)
            suppressSharedShelfMirroring = false
        } else {
            persistItemsToDisk()
        }

        windowController.tearDown()
        if isShelfVisible {
            isShelfVisible = false
            emitVisibilityHUD(isVisible: false)
        }
    }

    public func refreshPermissions() {
        // File Shelf does not require Accessibility or Screen Recording permissions.
        pruneUnavailableAndExpiredItems()
    }

    public func performDirectAction() {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        toggleShelf()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            FileShelfPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            FileShelfSettingsView(utility: self)
        )
    }

    // MARK: - Shelf Visibility & Actions

    public func showShelf() {
        guard configuration.isEnabled else { return }
        pendingEmptyDismissTask?.cancel()
        pendingEmptyDismissTask = nil
        wasRevealedByDrag = false
        pruneUnavailableAndExpiredItems()
        windowController.update(entries: displayEntries, allItems: items)
        windowController.show(nearCursor: nil)
    }

    public func hideShelf() {
        pendingEmptyDismissTask?.cancel()
        pendingEmptyDismissTask = nil
        wasRevealedByDrag = false
        windowController.hide()
    }

    public func toggleShelf() {
        guard configuration.isEnabled else { return }
        if isShelfVisible {
            hideShelf()
        } else {
            showShelf()
        }
    }

    public func clearAll() {
        let hadItems = !store.isEmpty
        let plan = store.clearAll()
        stagingManager.deleteManagedTemporaryFiles(plan.managedTemporaryURLsToDelete)
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
        // "Clear All" empties the shared shelf too, including entries this shelf never staged (e.g. missing files).
        sharedShelf.clearAll(sourceID: sharedSourceID)
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    public func removeItem(id: UUID) {
        removeItems(ids: [id])
    }

    public func removeStack(groupID: UUID) {
        let hadItems = !store.isEmpty
        let plan = store.removeStack(groupID: groupID)
        stagingManager.deleteManagedTemporaryFiles(plan.managedTemporaryURLsToDelete)
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
    }

    public func groupAllItems() {
        guard store.groupAllItems() != nil else { return }
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: false)
    }

    public func ungroupStack(groupID: UUID) {
        guard store.ungroupStack(groupID: groupID) > 0 else { return }
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: false)
    }

    public func ungroupAllStacks() {
        guard store.ungroupAllStacks() > 0 else { return }
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: false)
    }

    public func copyItem(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        _ = windowController.copyFilesToPasteboard([item.fileURL])
    }

    public func copyAllItems() {
        let urls = items.map(\.fileURL)
        guard !urls.isEmpty else { return }
        _ = windowController.copyFilesToPasteboard(urls)
    }

    public func revealItemInFinder(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        windowController.revealFilesInFinder([item.fileURL])
    }

    public func quickLookItem(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        windowController.previewFiles([item.fileURL])
    }

    public func addFilesViaOpenPanel() {
        guard configuration.isEnabled else { return }
        let panel = NSOpenPanel()
        panel.title = "Stage Files on File Shelf"
        panel.prompt = "Stage"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        _ = stageLocalFileURLs(panel.urls)
        showShelf()
    }

    // MARK: - Quick Send Actions

    public func icon(forQuickAction action: ShelfQuickAction, size: CGFloat = 20) -> NSImage {
        quickActionExecutor.icon(for: action, size: size)
    }

    public func addQuickSendApplicationsViaOpenPanel() {
        let picked = FileShelfQuickActionExecutor.pickApplicationsViaOpenPanel()
        guard !picked.isEmpty else { return }
        var updated = configuration
        updated.quickSendActions = ShelfQuickAction.sanitized(updated.quickSendActions + picked)
        updated.showQuickSendDock = true
        configuration = updated
    }

    public func addQuickSendAction(_ action: ShelfQuickAction) {
        var updated = configuration
        updated.quickSendActions = ShelfQuickAction.sanitized(updated.quickSendActions + [action])
        configuration = updated
    }

    public func removeQuickSendAction(id: String) {
        var updated = configuration
        updated.quickSendActions.removeAll { $0.id == id }
        configuration = updated
    }

    public func moveQuickSendAction(id: String, offset: Int) {
        var actions = configuration.quickSendActions
        guard let index = actions.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = max(0, min(actions.count - 1, index + offset))
        guard targetIndex != index else { return }
        let moved = actions.remove(at: index)
        actions.insert(moved, at: targetIndex)
        var updated = configuration
        updated.quickSendActions = actions
        configuration = updated
    }

    public func resetQuickSendActions() {
        var updated = configuration
        updated.quickSendActions = ShelfQuickAction.defaultActions
        configuration = updated
    }

    // MARK: - Private Wiring

    private func wireCallbacks() {
        hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleShelf()
        }

        dragMonitor.onRevealTriggered = { [weak self] cursor, trigger in
            guard let self, self.configuration.isEnabled else { return }
            self.pendingEmptyDismissTask?.cancel()
            self.pendingEmptyDismissTask = nil
            let wasHidden = !self.windowController.isVisible
            self.pruneUnavailableAndExpiredItems()
            self.windowController.update(entries: self.displayEntries, allItems: self.items)
            let forceNearCursor = (trigger == .shake || trigger == .modifier)
            self.windowController.show(nearCursor: cursor, forceNearCursor: forceNearCursor)
            if wasHidden {
                self.wasRevealedByDrag = true
            }
        }

        dragMonitor.onDragSessionEndedAfterReveal = { [weak self] in
            guard let self,
                  self.wasRevealedByDrag,
                  self.configuration.autoHideWhenEmpty,
                  self.store.isEmpty,
                  self.windowController.isVisible
            else { return }

            self.pendingEmptyDismissTask?.cancel()
            self.pendingEmptyDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled, let self else { return }
                self.pendingEmptyDismissTask = nil
                guard self.wasRevealedByDrag,
                      self.store.isEmpty,
                      self.windowController.isVisible,
                      !self.windowController.isDropTargeted
                else { return }
                self.wasRevealedByDrag = false
                self.windowController.hide()
            }
        }

        windowController.onDropPayload = { [weak self] payload in
            guard let self else { return false }
            let accepted = self.handleDropPayload(payload)
            if accepted {
                self.wasRevealedByDrag = false
                self.pendingEmptyDismissTask?.cancel()
                self.pendingEmptyDismissTask = nil
            }
            return accepted
        }

        windowController.onDragSessionActiveChanged = { [weak self] isActive in
            self?.dragMonitor.isInternalDragActive = isActive
        }

        windowController.onDragOutCompleted = { [weak self] itemIDs in
            self?.handleDragOutCompleted(itemIDs: itemIDs)
        }

        windowController.onRemoveItems = { [weak self] ids in
            self?.removeItems(ids: ids)
        }

        windowController.onGroupAll = { [weak self] in
            self?.groupAllItems()
        }

        windowController.onUngroupStack = { [weak self] groupID in
            self?.ungroupStack(groupID: groupID)
        }

        windowController.onUngroupAll = { [weak self] in
            self?.ungroupAllStacks()
        }

        windowController.onClearAll = { [weak self] in
            self?.clearAll()
        }

        windowController.onVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            if self.isShelfVisible != visible {
                self.isShelfVisible = visible
                self.emitVisibilityHUD(isVisible: visible)
                self.onStateChange?()
            }
        }

        windowController.onQuickActionClicked = { [weak self] action, anchorView in
            guard let self else { return false }
            return self.sendStagedItems(to: action, anchorView: anchorView)
        }

        windowController.onQuickActionDropPayload = { [weak self] payload, action, anchorView, isFromShelf in
            guard let self else { return false }
            return self.handleQuickSendDropPayload(
                payload,
                to: action,
                anchorView: anchorView,
                isFromShelf: isFromShelf
            )
        }

        windowController.onQuickSendAddApps = { [weak self] in
            self?.addQuickSendApplicationsViaOpenPanel()
        }

        windowController.onQuickSendRemoveAction = { [weak self] actionID in
            self?.removeQuickSendAction(id: actionID)
        }

        windowController.onQuickSendResetActions = { [weak self] in
            self?.resetQuickSendActions()
        }

        windowController.onQuickSendHideDock = { [weak self] in
            guard let self else { return }
            var updated = self.configuration
            updated.showQuickSendDock = false
            self.configuration = updated
        }
    }

    private func sendStagedItems(to action: ShelfQuickAction, anchorView: NSView) -> Bool {
        guard configuration.isEnabled else { return false }
        let urls = items.map(\.fileURL)
        guard !urls.isEmpty else { return false }
        return quickActionExecutor.perform(action, urls: urls, anchorView: anchorView)
    }

    private func handleQuickSendDropPayload(
        _ payload: ShelfDropPayload,
        to action: ShelfQuickAction,
        anchorView: NSView,
        isFromShelf: Bool
    ) -> Bool {
        guard configuration.isEnabled else { return false }

        let shouldAutoDismissAfterSend = !isFromShelf
            && wasRevealedByDrag
            && store.isEmpty
            && configuration.autoHideWhenEmpty
            && action.kind != .shareSheet

        let scheduleAutoDismissIfNeeded: () -> Void = { [weak self] in
            guard shouldAutoDismissAfterSend, let self else { return }
            self.pendingEmptyDismissTask?.cancel()
            self.pendingEmptyDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(620))
                guard !Task.isCancelled, let self else { return }
                self.pendingEmptyDismissTask = nil
                guard self.store.isEmpty,
                      self.windowController.isVisible,
                      !self.windowController.isDropTargeted
                else { return }
                self.wasRevealedByDrag = false
                self.windowController.hide()
            }
        }

        let makeTempCleanup: ([URL]) -> (@MainActor @Sendable () -> Void) = { [weak self] tempURLs in
            return { @MainActor [weak self] in
                guard let self else { return }
                let activePaths = Set(self.store.items.map(\.normalizedFilePath))
                let safeToDelete = tempURLs.filter { !activePaths.contains($0.standardizedFileURL.path) }
                if !safeToDelete.isEmpty {
                    self.stagingManager.deleteManagedTemporaryFiles(safeToDelete)
                }
            }
        }

        switch payload {
        case .fileURLs(let urls):
            let sent = quickActionExecutor.perform(action, urls: urls, anchorView: anchorView)
            if sent {
                scheduleAutoDismissIfNeeded()
            }
            return sent

        case .filePromises(let receivers):
            guard !receivers.isEmpty else { return false }
            stagingManager.receivePromisedFilesBatch(from: receivers) { [weak self, weak anchorView] materializedURLs in
                guard let self, !materializedURLs.isEmpty else { return }
                let sent = self.quickActionExecutor.perform(
                    action,
                    urls: materializedURLs,
                    anchorView: anchorView,
                    onTemporaryFilesDone: makeTempCleanup(materializedURLs)
                )
                if sent {
                    scheduleAutoDismissIfNeeded()
                }
            }
            return true

        case .imageData(let data, let ext, let suggestedName):
            guard let item = stagingManager.materializeImageData(
                data,
                fileExtension: ext,
                suggestedName: suggestedName,
                autoExpireMinutes: 0
            ) else { return false }
            let sent = quickActionExecutor.perform(
                action,
                urls: [item.fileURL],
                anchorView: anchorView,
                onTemporaryFilesDone: makeTempCleanup([item.fileURL])
            )
            if sent {
                scheduleAutoDismissIfNeeded()
            }
            return sent

        case .webURL(let webURL, let title):
            guard let item = stagingManager.materializeWebURL(
                webURL,
                title: title,
                autoExpireMinutes: 0
            ) else { return false }
            let sent = quickActionExecutor.perform(
                action,
                urls: [item.fileURL],
                anchorView: anchorView,
                onTemporaryFilesDone: makeTempCleanup([item.fileURL])
            )
            if sent {
                scheduleAutoDismissIfNeeded()
            }
            return sent

        case .textSnippet(let text):
            guard let item = stagingManager.materializeTextSnippet(
                text,
                autoExpireMinutes: 0
            ) else { return false }
            let sent = quickActionExecutor.perform(
                action,
                urls: [item.fileURL],
                anchorView: anchorView,
                onTemporaryFilesDone: makeTempCleanup([item.fileURL])
            )
            if sent {
                scheduleAutoDismissIfNeeded()
            }
            return sent
        }
    }

    private func handleDropPayload(_ payload: ShelfDropPayload) -> Bool {
        guard configuration.isEnabled else { return false }
        let expireMinutes = configuration.autoExpireMinutes

        switch payload {
        case .fileURLs(let urls):
            return stageLocalFileURLs(urls)

        case .filePromises(let receivers):
            guard !receivers.isEmpty else { return false }
            let shouldGroupBatch = configuration.groupMultiFileDrops
            let tracker = PromiseBatchTracker()
            for receiver in receivers {
                stagingManager.receivePromisedFiles(
                    from: receiver,
                    autoExpireMinutes: expireMinutes
                ) { [weak self] item in
                    guard let self else { return }
                    let added = self.store.addItems([item], groupAsStack: false)
                    for addedItem in added {
                        tracker.itemIDs.insert(addedItem.id)
                    }
                    if shouldGroupBatch && tracker.itemIDs.count >= 2 {
                        _ = self.store.groupItems(ids: tracker.itemIDs, groupID: tracker.groupID)
                    }
                    self.persistItemsToDisk()
                    self.syncStoreSnapshot(autoHideIfBecameEmpty: false)
                }
            }
            return true

        case .imageData(let data, let ext, let suggestedName):
            guard let item = stagingManager.materializeImageData(
                data,
                fileExtension: ext,
                suggestedName: suggestedName,
                autoExpireMinutes: expireMinutes
            ) else { return false }
            _ = store.addItem(item)
            persistItemsToDisk()
            syncStoreSnapshot(autoHideIfBecameEmpty: false)
            return true

        case .webURL(let webURL, let title):
            guard let item = stagingManager.materializeWebURL(
                webURL,
                title: title,
                autoExpireMinutes: expireMinutes
            ) else { return false }
            _ = store.addItem(item)
            persistItemsToDisk()
            syncStoreSnapshot(autoHideIfBecameEmpty: false)
            return true

        case .textSnippet(let text):
            guard let item = stagingManager.materializeTextSnippet(
                text,
                autoExpireMinutes: expireMinutes
            ) else { return false }
            _ = store.addItem(item)
            persistItemsToDisk()
            syncStoreSnapshot(autoHideIfBecameEmpty: false)
            return true
        }
    }

    @discardableResult
    private func stageLocalFileURLs(_ urls: [URL]) -> Bool {
        let expireMinutes = configuration.autoExpireMinutes
        let now = Date()
        let newItems = urls.compactMap {
            stagingManager.makeLocalShelfItem(for: $0, autoExpireMinutes: expireMinutes, now: now)
        }
        guard !newItems.isEmpty else { return false }
        let added = store.addItems(newItems, groupAsStack: configuration.groupMultiFileDrops)
        guard !added.isEmpty else { return false }
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: false)
        return true
    }

    private func handleDragOutCompleted(itemIDs: Set<UUID>) {
        let hadItems = !store.isEmpty
        let plan = store.recordDragOutCompleted(
            itemIDs: itemIDs,
            removeAfterDragOut: configuration.removeAfterDragOut
        )
        guard !plan.isEmpty else { return }

        // Delay deleting managed temporary files so receiving apps (e.g. Mail, Finder copy,
        // large uploads) have a generous grace period to finish reading after drag completion.
        let urlsToDelete = plan.managedTemporaryURLsToDelete
        if !urlsToDelete.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.dragOutTempCleanupDelay)
                guard let self else { return }
                let activePaths = Set(self.store.items.map(\.normalizedFilePath))
                let safeToDelete = urlsToDelete.filter { !activePaths.contains($0.standardizedFileURL.path) }
                if !safeToDelete.isEmpty {
                    self.stagingManager.deleteManagedTemporaryFiles(safeToDelete)
                }
            }
        }

        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
    }

    private func removeItems(ids: Set<UUID>) {
        let hadItems = !store.isEmpty
        let plan = store.removeItems(ids: ids)
        guard !plan.isEmpty else { return }
        stagingManager.deleteManagedTemporaryFiles(plan.managedTemporaryURLsToDelete)
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
    }

    private func pruneUnavailableAndExpiredItems() {
        let hadItems = !store.isEmpty
        let expiredPlan = store.pruneExpired(now: Date())
        if !expiredPlan.managedTemporaryURLsToDelete.isEmpty {
            stagingManager.deleteManagedTemporaryFiles(expiredPlan.managedTemporaryURLsToDelete)
        }
        if !expiredPlan.isEmpty {
            persistItemsToDisk()
            syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
        }

        let candidates: [(id: UUID, url: URL)] = store.items.map { ($0.id, $0.fileURL) }
        guard !candidates.isEmpty else { return }

        missingFilesPruneTask?.cancel()
        missingFilesPruneTask = Task { @MainActor [weak self] in
            let missingIDs: Set<UUID> = await Task.detached(priority: .utility) {
                var missing: Set<UUID> = []
                let fileManager = FileManager()
                for (id, url) in candidates {
                    if Task.isCancelled { return [] }
                    if !fileManager.fileExists(atPath: url.path) {
                        missing.insert(id)
                    }
                }
                return missing
            }.value

            guard !Task.isCancelled, let self else { return }
            self.missingFilesPruneTask = nil
            guard !missingIDs.isEmpty else { return }

            let hadItemsBeforePrune = !self.store.isEmpty
            let missingPlan = self.store.removeItems(ids: missingIDs)
            guard !missingPlan.isEmpty else { return }
            if !missingPlan.managedTemporaryURLsToDelete.isEmpty {
                self.stagingManager.deleteManagedTemporaryFiles(missingPlan.managedTemporaryURLsToDelete)
            }
            self.persistItemsToDisk()
            self.syncStoreSnapshot(autoHideIfBecameEmpty: hadItemsBeforePrune)
        }
    }

    private func syncStoreSnapshot(autoHideIfBecameEmpty: Bool) {
        items = store.items
        displayEntries = store.displayEntries
        windowController.update(entries: displayEntries, allItems: items)
        mirrorToSharedShelf()
        reconcileExpirationTimer()

        if autoHideIfBecameEmpty && store.isEmpty && configuration.autoHideWhenEmpty {
            windowController.hide()
        }

        onStateChange?()
    }

    // MARK: - Shared Shelf Sync (with the notch shelf)

    private func startSharedShelfSync() {
        // Push what this shelf already has (persisted items), then pull what the notch shelf has.
        // While disabled, only record it: a file removed from the notch shelf must not be pushed back.
        suppressSharedShelfMirroring = !configuration.isEnabled
        mirrorToSharedShelf()
        suppressSharedShelfMirroring = false
        if sharedShelfObserver == nil {
            sharedShelfObserver = sharedShelf.observeChanges(excluding: sharedSourceID) { [weak self] in
                self?.reconcileFromSharedShelf()
            }
        }
        reconcileFromSharedShelf()
    }

    private func stopSharedShelfSync() {
        if let observer = sharedShelfObserver {
            NotificationCenter.default.removeObserver(observer)
            sharedShelfObserver = nil
        }
    }

    /// Pushes additions/removals of non-managed file references into `SharedShelfStore`.
    /// Always records the new `mirroredPaths`; only pushes when the change originated here.
    private func mirrorToSharedShelf() {
        var urlsByPath: [String: URL] = [:]
        for item in store.items where !item.isManagedTemporaryFile {
            urlsByPath[item.normalizedFilePath] = item.fileURL
        }
        let newPaths = Set(urlsByPath.keys)
        let oldPaths = mirroredPaths
        mirroredPaths = newPaths

        guard !isSyncingFromSharedStore, !suppressSharedShelfMirroring else { return }
        let removed = oldPaths.subtracting(newPaths).map { URL(fileURLWithPath: $0) }
        let added = newPaths.subtracting(oldPaths).compactMap { urlsByPath[$0] }
        if !removed.isEmpty {
            sharedShelf.removeFileURLs(removed, sourceID: sharedSourceID)
        }
        if !added.isEmpty {
            sharedShelf.addFileURLs(added, sourceID: sharedSourceID)
        }
    }

    /// Applies the notch shelf's file additions/removals to the staged items. Never shows the shelf window.
    private func reconcileFromSharedShelf() {
        guard isStarted, configuration.isEnabled, !isSyncingFromSharedStore else { return }
        isSyncingFromSharedStore = true
        defer { isSyncingFromSharedStore = false }

        let hadItems = !store.isEmpty
        let storePaths = sharedShelf.fileEntryPaths
        var changed = false

        // Removals: previously mirrored, non-managed items that are no longer in the shared store.
        let staleIDs = Set(
            store.items
                .filter {
                    !$0.isManagedTemporaryFile
                        && mirroredPaths.contains($0.normalizedFilePath)
                        && !storePaths.contains($0.normalizedFilePath)
                }
                .map(\.id)
        )
        if !staleIDs.isEmpty {
            // Non-managed items never own temporary files, so the cleanup plan has nothing to delete.
            changed = !store.removeItems(ids: staleIDs).isEmpty
        }

        // Additions: existing files in the shared store that aren't staged yet.
        let stagedPaths = Set(store.items.map(\.normalizedFilePath))
        let newItems = stagingManager.makeLocalShelfItems(
            for: sharedShelf.resolveFileURLs(),
            excludingPaths: stagedPaths,
            // Files that arrive from the notch shelf don't get this shelf's expiry timer, which would
            // otherwise silently remove them from the notch shelf as well.
            autoExpireMinutes: 0
        )
        if !store.addItems(newItems, groupAsStack: false).isEmpty {
            changed = true
        }

        guard changed else { return }
        persistItemsToDisk()
        syncStoreSnapshot(autoHideIfBecameEmpty: hadItems)
    }

    // MARK: - Configuration & Timers

    private func handleConfigurationChange(
        from oldValue: FileShelfConfiguration,
        to newValue: FileShelfConfiguration
    ) {
        windowController.apply(configuration: newValue)
        dragMonitor.updateConfiguration(newValue)

        if newValue.isEnabled != oldValue.isEnabled
            || newValue.toggleShortcut != oldValue.toggleShortcut
        {
            reconcileHotkey()
        }

        if !newValue.isEnabled {
            dragMonitor.stop()
            stopExpirationTimer()
            windowController.hide()
            onStateChange?()
            return
        }

        if newValue.isEnabled && !oldValue.isEnabled && isStarted {
            reconcileFromSharedShelf()
        }

        if newValue.autoExpireMinutes != oldValue.autoExpireMinutes {
            // Expiring a file that came from the notch shelf would remove it from there as well.
            let notchPaths = sharedShelf.entries
                .filter { $0.source != .floatingShelf }
                .compactMap(\.normalizedFilePath)
            store.applyExpirationPolicy(
                autoExpireMinutes: newValue.autoExpireMinutes,
                neverExpiringPaths: Set(notchPaths)
            )
            persistItemsToDisk()
            pruneUnavailableAndExpiredItems()
        }

        if newValue.persistAcrossRestarts != oldValue.persistAcrossRestarts {
            if newValue.persistAcrossRestarts {
                persistItemsToDisk()
            } else {
                try? FileManager.default.removeItem(at: persistenceURL)
            }
        }

        if isStarted {
            reconcileDragMonitor()
            reconcileExpirationTimer()
        }

        onStateChange?()
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func reconcileDragMonitor() {
        guard isStarted, configuration.isEnabled, configuration.hasAnyDragTriggerEnabled else {
            dragMonitor.stop()
            return
        }
        dragMonitor.start()
    }

    private func reconcileExpirationTimer() {
        let needsTimer = isStarted
            && configuration.isEnabled
            && items.contains(where: { $0.expiresAt != nil })
        if needsTimer {
            if expirationTimer == nil {
                let timer = Timer(
                    timeInterval: Self.expirationCheckInterval,
                    repeats: true
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.pruneUnavailableAndExpiredItems()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                expirationTimer = timer
            }
        } else {
            stopExpirationTimer()
        }
    }

    private func stopExpirationTimer() {
        expirationTimer?.invalidate()
        expirationTimer = nil
    }

    // MARK: - Persistence

    private func loadPersistedItemsIfEnabled() {
        guard configuration.persistAcrossRestarts else {
            stagingManager.cleanOrphanedStagingFiles(keeping: [])
            return
        }

        if FileManager.default.fileExists(atPath: persistenceURL.path) {
            do {
                store = try FileShelfStore.decodeJSON(Data(contentsOf: persistenceURL))
            } catch {
                recoverFromUnreadablePersistence(error)
            }
            let expiredPlan = store.pruneExpired(now: Date())
            let missingPlan = store.pruneMissingFiles { url in
                FileManager.default.fileExists(atPath: url.path)
            }
            stagingManager.deleteManagedTemporaryFiles(
                expiredPlan.managedTemporaryURLsToDelete + missingPlan.managedTemporaryURLsToDelete
            )
        }

        let activeManagedURLs = Set(
            store.items
                .filter(\.isManagedTemporaryFile)
                .map(\.fileURL)
        )
        stagingManager.cleanOrphanedStagingFiles(keeping: activeManagedURLs)
        persistItemsToDisk()
        items = store.items
        displayEntries = store.displayEntries
        windowController.update(entries: displayEntries, allItems: items)
    }

    /// Keeps a copy of the unreadable file and rebuilds the shelf from its readable items plus everything in the
    /// staging folder, which would otherwise be deleted as orphaned.
    private func recoverFromUnreadablePersistence(_ error: Error) {
        DieuthynoLog.shelf.error("File Shelf items are unreadable, recovering: \(error.localizedDescription, privacy: .public)")
        store = (try? Data(contentsOf: persistenceURL)).map(FileShelfStore.decodeReadableItems) ?? FileShelfStore()
        store.addItems(
            stagingManager.recoverStagedItems(
                excludingPaths: Set(store.items.map(\.normalizedFilePath)),
                autoExpireMinutes: configuration.autoExpireMinutes
            )
        )

        let backupURL = persistenceURL.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: persistenceURL, to: backupURL)
    }

    private func persistItemsToDisk() {
        guard configuration.persistAcrossRestarts else { return }
        let directory = persistenceURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if let data = try? store.encodeJSON() {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func emitVisibilityHUD(isVisible: Bool) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: isVisible ? "File Shelf Shown" : "File Shelf Hidden",
                subtitle: statusLine,
                symbolName: menuBarSymbolName,
                accent: isVisible ? .blue : .gray,
                duration: 1.5
            )
        )
    }
}

// MARK: - Shortcuts

public extension FileShelfUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Toggle File Shelf",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
