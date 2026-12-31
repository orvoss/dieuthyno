import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class QuickNoteUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.utility.quickNote.configuration"

    public let descriptor = UtilityDescriptor(
        id: "quick-note",
        name: "Quick Note",
        shortName: "Notes",
        subtitle: "Instant floating scratchpad with autosave",
        symbolName: "note.text"
    )

    /// The global shortcut uses Carbon hotkeys, which need no permissions.
    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    public var configuration: QuickNoteConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            windowController.apply(configuration: configuration)

            if configuration.isEnabled != oldValue.isEnabled
                || configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            if !configuration.isEnabled {
                windowController.dismiss(.shutdown)
            }
            if configuration.customFilePath != oldValue.customFilePath {
                // A no-op when the change came from `changeStorage`, which switches first.
                do {
                    try windowController.switchStore(to: currentStore)
                } catch {
                    lastSaveError = error.localizedDescription
                }
                refreshNoteSnapshot()
            }
            if !Self.isGeometryOnlyChange(from: oldValue, to: configuration) {
                onStateChange?()
            }
        }
    }

    /// Statistics for the most recently saved (or loaded) note text.
    public private(set) var noteStats: QuickNoteStats = .empty
    public private(set) var lastSavedAt: Date?
    public private(set) var lastSaveError: String?
    public private(set) var isNoteOpen: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let configStore: CodableDefaultsStore<QuickNoteConfiguration>
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private let windowController: QuickNoteWindowController
    @ObservationIgnored
    private var isStarted: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var prefersDirectTileAction: Bool {
        configuration.isEnabled && configuration.openNoteOnTileClick
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else { return .disabled }
        if hotkeyRegistrationFailed {
            return .error("Shortcut unavailable")
        }
        if lastSaveError != nil {
            return .error("Can't save note")
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else { return "Quick Note is off" }
        if isNoteOpen { return "Note open" }
        if let shortcut = configuration.toggleShortcut {
            return "Press \(shortcut.displayString) to open"
        }
        return "No shortcut set"
    }

    /// Resolved location of the note file.
    public var noteFileURL: URL {
        currentStore.fileURL
    }

    /// Note file path with the home directory abbreviated to `~`.
    public var noteFileDisplayPath: String {
        (noteFileURL.path as NSString).abbreviatingWithTildeInPath
    }

    public var isUsingDefaultFile: Bool {
        configuration.customFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var directActionLabel: String? {
        isEnabled ? (isNoteOpen ? "Hide" : "Open") : nil
    }

    public func performBridgeDirectAction() {
        if isNoteOpen {
            closeNote()
        } else {
            openNote()
        }
    }

    public init(defaults: UserDefaults = .standard) {
        let configStore = CodableDefaultsStore<QuickNoteConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "QuickNote"
        )
        let loaded = configStore.load(default: QuickNoteConfiguration())
        self.configStore = configStore
        self.configuration = loaded
        self.windowController = QuickNoteWindowController(
            configuration: loaded,
            store: Self.makeStore(for: loaded)
        )

        windowController.onTextSaved = { [weak self] stats, date in
            guard let self else { return }
            self.noteStats = stats
            self.lastSavedAt = date
            if self.lastSaveError != nil {
                self.lastSaveError = nil
                self.onStateChange?()
            }
        }
        windowController.onSaveFailed = { [weak self] message in
            guard let self else { return }
            self.lastSaveError = message
            self.onStateChange?()
        }
        windowController.onVisibilityChange = { [weak self] isVisible in
            guard let self else { return }
            self.isNoteOpen = isVisible
            self.onStateChange?()
        }
        windowController.onGeometryChange = { [weak self] frame in
            self?.rememberGeometry(frame)
        }
        windowController.onFontSizeChange = { [weak self] fontSize in
            guard let self else { return }
            var updated = self.configuration
            updated.fontSize = fontSize
            self.configuration = updated
        }

        hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.handleHotkey()
        }
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        reconcileHotkey()
        refreshNoteSnapshot()
    }

    public func stop() {
        isStarted = false
        windowController.tearDown()
        hotkeyManager.unregister()
    }

    public func refreshPermissions() {
        refreshNoteSnapshot()
    }

    public func performDirectAction() {
        openNote()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            QuickNotePopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            QuickNoteSettingsView(utility: self)
        )
    }

    // MARK: - Note actions

    /// Opens the floating note and focuses it for typing. Brings it forward if it is already open.
    public func openNote() {
        guard configuration.isEnabled else { return }
        windowController.show()
    }

    /// Opens the note, or saves and closes it when it is already focused.
    public func toggleNote() {
        guard configuration.isEnabled else { return }
        windowController.toggle()
    }

    public func closeNote() {
        windowController.dismiss(.userRequest)
    }

    @discardableResult
    public func copyNote() -> Bool {
        windowController.copyNoteToPasteboard()
    }

    /// Re-reads the note (live text when the panel exists, file contents otherwise) for the popover preview.
    public func refreshNoteSnapshot() {
        let text = windowController.currentText()
        noteStats = QuickNoteStats(text: text)
        lastSavedAt = currentStore.modificationDate()
    }

    public func revealFileInFinder() {
        let flushed = windowController.flushSave()
        let store = currentStore
        if flushed && !store.fileExists {
            // Create it so Finder has something to select.
            try? store.save(windowController.currentText())
        }
        if store.fileExists {
            NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
        } else {
            NSWorkspace.shared.open(store.fileURL.deletingLastPathComponent())
        }
    }

    // MARK: - Settings actions

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    /// Asks for a note file (or a folder to keep `quick-note.md` in) and switches to it.
    public func chooseStorageFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Quick Note File"
        panel.message = "Choose a text file, or a folder to keep quick-note.md in."
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = noteFileURL.deletingLastPathComponent()

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setCustomFilePath(url.path)
    }

    public func resetStorageFileToDefault() {
        changeStorage(to: "")
    }

    public func resetPanelSize() {
        var updated = configuration
        updated.panelWidth = QuickNoteConfiguration.defaultPanelWidth
        updated.panelHeight = QuickNoteConfiguration.defaultPanelHeight
        configuration = updated
        windowController.resizeVisiblePanel(
            width: updated.panelWidth,
            height: updated.panelHeight
        )
    }

    // MARK: - Private

    private var currentStore: QuickNoteStore {
        Self.makeStore(for: configuration)
    }

    private func setCustomFilePath(_ path: String) {
        let defaultDirectory = QuickNoteStore.defaultDirectory()
        let resolved = QuickNoteStore.resolveFileURL(customPath: path, defaultDirectory: defaultDirectory)
        let defaultURL = QuickNoteStore.resolveFileURL(customPath: "", defaultDirectory: defaultDirectory)
        if resolved.standardizedFileURL.path == defaultURL.standardizedFileURL.path {
            changeStorage(to: "")
        } else {
            changeStorage(to: resolved.path)
        }
    }

    /// Switches the note file, and records the new path only once the switch has worked.
    private func changeStorage(to customFilePath: String) {
        var updated = configuration
        updated.customFilePath = customFilePath
        let newStore = Self.makeStore(for: updated)

        do {
            do {
                try windowController.switchStore(to: newStore)
            } catch QuickNoteSwitchError.unsavedText {
                guard confirmCopyAndSwitch() else { return }
                guard windowController.copyNoteToPasteboard() else { return }
                try windowController.switchStore(to: newStore, discardingUnsavedText: true)
            }
            configuration.customFilePath = customFilePath
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn't switch to “\(newStore.fileURL.lastPathComponent)”"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func confirmCopyAndSwitch() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your latest changes couldn't be saved"
        alert.informativeText = "Opening another file will replace the text in the note. "
            + "You can copy the current text to the clipboard first."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Copy Note and Switch")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func handleHotkey() {
        toggleNote()
    }

    private func rememberGeometry(_ frame: QuickNoteRect) {
        var updated = configuration
        updated.panelWidth = frame.width
        updated.panelHeight = frame.height
        updated.lastOriginX = frame.x
        updated.lastOriginY = frame.y
        configuration = updated
    }

    private func reconcileHotkey() {
        guard isStarted else { return }
        let shortcut = configuration.isEnabled ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        configStore.save(configuration)
    }

    private static func makeStore(for configuration: QuickNoteConfiguration) -> QuickNoteStore {
        QuickNoteStore(
            fileURL: QuickNoteStore.resolveFileURL(
                customPath: configuration.customFilePath,
                defaultDirectory: QuickNoteStore.defaultDirectory()
            )
        )
    }

    /// `true` when only remembered panel size/position changed, which needs no UI refresh.
    private static func isGeometryOnlyChange(from old: QuickNoteConfiguration, to new: QuickNoteConfiguration) -> Bool {
        var probe = new
        probe.panelWidth = old.panelWidth
        probe.panelHeight = old.panelHeight
        probe.lastOriginX = old.lastOriginX
        probe.lastOriginY = old.lastOriginY
        return probe == old
    }
}

// MARK: - Shortcuts

public extension QuickNoteUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: hotkeyManager.bindingID,
                title: "Open Quick Note",
                shortcut: Binding(
                    get: { self.configuration.toggleShortcut },
                    set: { self.configuration.toggleShortcut = $0 }
                ),
                registrationFailed: hotkeyRegistrationFailed
            )
        ]
    }
}
