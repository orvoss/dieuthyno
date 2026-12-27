//
//  MaccyManager.swift
//  boringNotch
//
//  Manages live reading, searching, copying, and Shelf handoff for Maccy clipboard history.
//

import AppKit
import Combine
import Defaults
import Foundation

extension Notification.Name {
    static let maccyFocusSearch = Notification.Name("maccyFocusSearch")
}

/// Lightweight slice observed by ContentView so notch layout doesn't re-render on search/selection ticks.
@MainActor
final class MaccyNotchState: ObservableObject {
    @Published var isKeepingNotchOpen: Bool = false
}

@MainActor
final class MaccyManager: ObservableObject {
    static let shared = MaccyManager()

    let notchState = MaccyNotchState()

    @Published private(set) var items: [MaccyClipboardItem] = []
    @Published var searchQuery: String = ""
    @Published var selectedFilter: MaccyFilter = .all
    @Published var selectedItemID: Int64?
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var permissionDeniedPath: String?
    @Published private(set) var detectedDatabasePath: String?
    @Published private(set) var detectedSource: MaccyDatabaseSource = .notFound
    @Published private(set) var lastCopiedItemID: Int64?
    @Published private(set) var statusToast: String?
    @Published private(set) var lastUpdated: Date?

    private let imageCache = NSCache<NSNumber, NSImage>()
    private let appIconCache = NSCache<NSString, NSImage>()

    private var refreshTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var copiedResetTask: Task<Void, Never>?
    private var watcherDebounceTask: Task<Void, Never>?
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedDirectoryFD: Int32 = -1
    private var watchedDirectoryPath: String?
    private var walWatcher: DispatchSourceFileSystemObject?
    private var isTabActive: Bool = false
    private var cancellables = Set<AnyCancellable>()

    private init() {
        imageCache.countLimit = 80
        appIconCache.countLimit = 64

        Defaults.publisher(.maccyCustomDatabasePath)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stopWatchingDirectory()
                    self?.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.maccyMaxItems)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh(force: true)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Filtered Items & Selection

    var filteredItems: [MaccyClipboardItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tokens = query.isEmpty ? [] : query.split(whereSeparator: \.isWhitespace).map(String.init)

        return items.filter { item in
            guard selectedFilter.matches(item) else { return false }
            guard !tokens.isEmpty else { return true }
            return tokens.allSatisfy { item.searchBlob.contains($0) }
        }
    }

    var selectedItem: MaccyClipboardItem? {
        let visible = filteredItems
        if let id = selectedItemID, let match = visible.first(where: { $0.id == id }) {
            return match
        }
        return visible.first
    }

    var pinnedCount: Int {
        items.reduce(0) { $0 + ($1.isPinned ? 1 : 0) }
    }

    func moveSelection(by delta: Int) {
        let visible = filteredItems
        guard !visible.isEmpty else {
            selectedItemID = nil
            return
        }
        if let currentID = selectedItemID,
           let idx = visible.firstIndex(where: { $0.id == currentID }) {
            let next = max(0, min(visible.count - 1, idx + delta))
            selectedItemID = visible[next].id
        } else {
            selectedItemID = visible.first?.id
        }
    }

    func syncSelectionWithFilteredItems() {
        let visible = filteredItems
        if let id = selectedItemID, visible.contains(where: { $0.id == id }) {
            return
        }
        selectedItemID = visible.first?.id
    }

    // MARK: - Lifecycle

    func handleTabOpened() {
        isTabActive = true
        refresh(force: true)
        startWatchingDirectoryIfPossible()
    }

    func handleTabClosed() {
        isTabActive = false
        notchState.isKeepingNotchOpen = false
        stopWatchingDirectory()
    }

    func setKeepingNotchOpen(_ keepOpen: Bool) {
        if notchState.isKeepingNotchOpen != keepOpen {
            notchState.isKeepingNotchOpen = keepOpen
        }
    }

    // MARK: - Loading

    func refresh(force: Bool = false) {
        if isLoading && !force { return }
        refreshTask?.cancel()
        isLoading = true

        let customPath = Defaults[.maccyCustomDatabasePath]
        let limit = max(20, min(Defaults[.maccyMaxItems], 500))

        refreshTask = Task { [weak self] in
            let outcome: Result<(url: URL, source: MaccyDatabaseSource, items: [MaccyClipboardItem]), MaccyDatabaseError> = await Task.detached(priority: .userInitiated) {
                guard let resolved = MaccySQLiteReader.resolveDatabaseLocation(customPath: customPath) else {
                    return .failure(.notFound)
                }
                do {
                    let loaded = try MaccySQLiteReader.loadItems(from: resolved.url, limit: limit)
                    return .success((resolved.url, resolved.source, loaded))
                } catch let dbErr as MaccyDatabaseError {
                    return .failure(dbErr)
                } catch {
                    return .failure(.queryFailed(message: error.localizedDescription))
                }
            }.value

            guard let self, !Task.isCancelled else { return }
            self.isLoading = false

            switch outcome {
            case .success(let payload):
                // Row IDs are only unique within one database.
                if self.detectedDatabasePath != payload.url.path {
                    self.imageCache.removeAllObjects()
                }
                self.detectedDatabasePath = payload.url.path
                self.detectedSource = payload.source
                self.errorMessage = nil
                self.permissionDeniedPath = nil
                self.items = payload.items
                self.lastUpdated = Date()
                self.syncSelectionWithFilteredItems()
                if self.isTabActive {
                    self.startWatchingDirectoryIfPossible()
                }
            case .failure(let err):
                if case .permissionDenied(let path) = err {
                    self.permissionDeniedPath = path
                    self.detectedDatabasePath = path
                } else if case .notFound = err {
                    self.detectedDatabasePath = nil
                    self.detectedSource = .notFound
                    self.permissionDeniedPath = nil
                }
                self.errorMessage = err.localizedDescription
            }
        }
    }

    // MARK: - File System Watcher

    private func startWatchingDirectoryIfPossible() {
        guard let dbPath = detectedDatabasePath else { return }
        defer { watchWriteAheadLog(dbPath: dbPath) }
        let dirPath = URL(fileURLWithPath: dbPath).deletingLastPathComponent().path
        if watchedDirectoryPath == dirPath, directoryWatcher != nil {
            return
        }
        stopWatchingDirectory()

        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRefresh()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        watchedDirectoryFD = fd
        watchedDirectoryPath = dirPath
        directoryWatcher = source
        source.resume()
    }

    /// Appends to an existing WAL file don't change the directory, so it needs its own watcher.
    /// Re-armed after every load because SQLite may delete and recreate the file.
    private func watchWriteAheadLog(dbPath: String) {
        walWatcher?.cancel()
        walWatcher = nil

        let fd = open(dbPath + "-wal", O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRefresh()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        walWatcher = source
        source.resume()
    }

    private func stopWatchingDirectory() {
        walWatcher?.cancel()
        walWatcher = nil
        watcherDebounceTask?.cancel()
        watcherDebounceTask = nil
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedDirectoryFD = -1
        watchedDirectoryPath = nil
    }

    private func scheduleDebouncedRefresh() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.isTabActive else { return }
            self.refresh(force: true)
        }
    }

    // MARK: - Copy, Paste, and Shelf Actions

    func copyItem(
        _ item: MaccyClipboardItem,
        plainTextOnly: Bool = false,
        pasteAfterCopy: Bool? = nil,
        closeNotch: (() -> Void)? = nil
    ) {
        let asPlainText = Self.copiesAsPlainText(item, requested: plainTextOnly)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if asPlainText {
            let text = item.plainText ?? item.displayTitle
            pasteboard.setString(text, forType: .string)
        } else {
            let pbItems = Self.pasteboardItems(for: item.contents)
            if pbItems.isEmpty {
                pasteboard.setString(item.plainText ?? item.displayTitle, forType: .string)
            } else {
                pasteboard.writeObjects(pbItems)
            }
        }

        if Defaults[.enableHaptics] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }

        lastCopiedItemID = item.id
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            if self.lastCopiedItemID == item.id {
                self.lastCopiedItemID = nil
            }
        }

        let shouldPaste = pasteAfterCopy ?? Defaults[.maccyPasteOnSelect]
        let shouldClose = shouldPaste || Defaults[.maccyCloseOnCopy]

        showToast(asPlainText ? "Copied as plain text" : (shouldPaste ? "Pasting…" : "Copied to clipboard"))

        if shouldClose {
            closeNotch?()
        }

        if shouldPaste {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                Self.synthesizeCommandV()
            }
        }
    }

    /// An image without any text has no plain form, so it is copied as the image.
    nonisolated static func copiesAsPlainText(_ item: MaccyClipboardItem, requested: Bool) -> Bool {
        requested && (item.plainText != nil || item.kind != .image)
    }

    /// A pasteboard item holds one value per type, so every file after the first needs its own item.
    nonisolated static func pasteboardItems(for contents: [MaccyContent]) -> [NSPasteboardItem] {
        var items: [NSPasteboardItem] = []
        var hasFileURL = false
        for content in contents {
            // Skip transient/internal Maccy markers when re-copying.
            if content.type.hasPrefix("org.p0deje.Maccy") { continue }
            let isFileURL = content.type == "public.file-url"
            let needsNewItem = items.isEmpty || (isFileURL && hasFileURL)
            if needsNewItem {
                items.append(NSPasteboardItem())
            }
            let target = isFileURL ? items[items.count - 1] : items[0]
            target.setData(content.value, forType: NSPasteboard.PasteboardType(content.type))
            if isFileURL {
                hasFileURL = true
            }
        }
        return items
    }

    func sendToShelf(_ item: MaccyClipboardItem) {
        Task { @MainActor in
            var shelfItems: [ShelfItem] = []

            if !item.fileURLs.isEmpty {
                for url in item.fileURLs where FileManager.default.fileExists(atPath: url.path) {
                    if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        shelfItems.append(ShelfItem(kind: .file(bookmark: bookmark), isTemporary: false))
                    } else if let bookmark = try? url.bookmarkData() {
                        shelfItems.append(ShelfItem(kind: .file(bookmark: bookmark), isTemporary: false))
                    }
                }
            } else if let imageData = item.imageData {
                let ext = item.contents.first(where: { $0.type == "public.jpeg" }) != nil ? "jpg" : "png"
                let filename = "Maccy-\(item.id).\(ext)"
                if let tempURL = await TemporaryFileStorageService.shared.createTempFile(for: .data(imageData, suggestedName: filename)),
                   let bookmark = try? tempURL.bookmarkData() {
                    shelfItems.append(ShelfItem(kind: .file(bookmark: bookmark), isTemporary: true))
                }
            } else if let urlStr = item.urlString, let url = URL(string: urlStr) {
                shelfItems.append(ShelfItem(kind: .link(url: url), isTemporary: false))
            } else if let text = item.plainText, !text.isEmpty {
                shelfItems.append(ShelfItem(kind: .text(string: text), isTemporary: false))
            }

            guard !shelfItems.isEmpty else {
                showToast("Nothing to send to Shelf")
                return
            }

            ShelfStateViewModel.shared.add(shelfItems)
            if Defaults[.enableHaptics] {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
            showToast("Sent to Shelf")
        }
    }

    func openMaccyApp() {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.p0deje.Maccy") {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func pickCustomDatabase() {
        setKeepingNotchOpen(true)
        let panel = NSOpenPanel()
        panel.title = "Select Maccy Storage.sqlite"
        panel.message = "Choose Maccy's Storage.sqlite database file."
        panel.showsHiddenFiles = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = MaccySQLiteReader.appStoreDatabaseURL().deletingLastPathComponent()

        let response = panel.runModal()
        setKeepingNotchOpen(false)
        if response == .OK, let url = panel.url {
            Defaults[.maccyCustomDatabasePath] = url.path
            refresh(force: true)
        }
    }

    // MARK: - Cached Media Helpers

    func imageThumbnail(for item: MaccyClipboardItem) -> NSImage? {
        guard let data = item.imageData else { return nil }
        let key = NSNumber(value: item.id)
        if let cached = imageCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(data: data) else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }

    func appIcon(for bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = appIconCache.object(forKey: key) {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 16, height: 16)
        appIconCache.setObject(icon, forKey: key)
        return icon
    }

    // MARK: - Helpers

    private func showToast(_ message: String) {
        statusToast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard let self, !Task.isCancelled else { return }
            self.statusToast = nil
        }
    }

    private static func synthesizeCommandV() {
        guard AXIsProcessTrusted() else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        // Virtual keycode 9 = 'v' on US ANSI layout
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
