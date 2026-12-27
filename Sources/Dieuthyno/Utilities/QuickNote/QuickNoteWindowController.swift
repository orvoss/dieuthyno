import AppKit
import Foundation
import DieuthynoCore

// MARK: - Supporting views

/// Plain-text editor that dismisses on Escape and draws a placeholder while empty.
@MainActor
private final class QuickNoteTextView: NSTextView {
    var onEscape: (() -> Void)?
    var placeholder: String = ""

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.placeholderTextColor
        ]
        let padding = textContainer?.lineFragmentPadding ?? 5
        let origin = NSPoint(x: textContainerInset.width + padding, y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// Translucent rounded backdrop whose hairline border follows the effective appearance.
@MainActor
private final class QuickNoteBackdropView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Small capsule behind the status text in the header.
@MainActor
private final class QuickNotePillView: NSView {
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
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        }
    }
}

/// Serializes disk writes off the main actor while allowing synchronous flushes on shutdown.
private final class QuickNoteSaveCoordinator: Sendable {
    private let queue = DispatchQueue(label: "dieuthyno.quickNote.save", qos: .utility)

    func saveAsync(_ text: String, to store: QuickNoteStore) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try store.save(text)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func saveSync(_ text: String, to store: QuickNoteStore) throws {
        try queue.sync {
            try store.save(text)
        }
    }
}

enum QuickNoteSwitchError: LocalizedError {
    case unsavedText

    var errorDescription: String? {
        "The current note has text that couldn't be saved to its file."
    }
}

// MARK: - Controller

/// Owns the floating note panel: presentation, focus handling, and autosave.
@MainActor
final class QuickNoteWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate {
    enum DismissReason {
        /// Escape, the close button, ⌘W, or the global shortcut. Focus is handed back to the previous app.
        case userRequest
        /// The note lost focus (user clicked elsewhere). Focus is left where the user put it.
        case focusLost
        /// The utility is stopping or being disabled.
        case shutdown
    }

    private enum StatusKind {
        case saved
        case saving
        case failed
    }

    /// Resign events inside this window after `show()` are treated as activation noise.
    private static let presentationGrace: TimeInterval = 0.15
    private static let autosaveDelay: Duration = .milliseconds(300)
    private static let geometryDelay: Duration = .milliseconds(400)
    private static let cornerRadius: CGFloat = 14
    private static let headerHeight: CGFloat = 34

    /// A successful write to disk, with stats for the saved text.
    var onTextSaved: ((QuickNoteStats, Date) -> Void)?
    var onSaveFailed: ((String) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?
    /// Final (debounced) panel frame after the user moved or resized the note.
    var onGeometryChange: ((QuickNoteRect) -> Void)?
    /// Invoked when the user adjusts font size via keyboard zoom shortcuts (`⌘+` / `⌘-` / `⌘0`).
    var onFontSizeChange: ((Double) -> Void)?

    private(set) var configuration: QuickNoteConfiguration
    private var store: QuickNoteStore
    private let saveCoordinator = QuickNoteSaveCoordinator()

    private var panel: QuickNotePanel?
    private var textView: QuickNoteTextView?
    private var scrollView: NSScrollView?
    private var statusLabel: NSTextField?
    private var pinButton: NSButton?

    private var lastSavedText: String?
    private var currentStats: QuickNoteStats = .empty
    private var saveFailed = false
    /// The note file couldn't be read, so its contents are unknown. Editing and saving are blocked until a
    /// read succeeds; otherwise typed text could never be saved without overwriting the file.
    private var loadFailed = false {
        didSet { updatePlaceholder() }
    }
    private var isPinnedForSession = false
    private var transientStatus: String?

    private var autosaveTask: Task<Void, Never>?
    private var geometryTask: Task<Void, Never>?
    private var transientStatusTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var resignObserver: NSObjectProtocol?

    private var previousApp: NSRunningApplication?
    private var isHiding = false
    private var isApplyingFrame = false
    private var presentedAt: TimeInterval = 0
    private var presentationGeneration: UInt64 = 0
    private var saveGeneration: UInt64 = 0
    private var lastReportedFrame: QuickNoteRect?

    private var shouldDismissOnBlur: Bool {
        configuration.dismissOnBlur && !isPinnedForSession
    }

    init(configuration: QuickNoteConfiguration, store: QuickNoteStore) {
        self.configuration = configuration
        self.store = store
        super.init()
    }

    // MARK: Public API

    var isVisible: Bool {
        panel?.isVisible == true
    }

    /// Live editor text when the panel exists, otherwise the file on disk.
    func currentText() -> String {
        // A hidden panel keeps its old text, so pick up outside edits first.
        if !isVisible { syncFromDiskIfClean() }
        return textView?.string ?? store.load()
    }

    func apply(configuration newConfiguration: QuickNoteConfiguration) {
        let old = configuration
        configuration = newConfiguration
        guard textView != nil else { return }
        if old.fontSize != newConfiguration.fontSize || old.useMonospaceFont != newConfiguration.useMonospaceFont {
            applyFont()
        }
    }

    /// Points the note at a different file. An existing target file is loaded, while a missing one is
    /// created from the current text. Throws without changing anything if the target can't be used, or if
    /// loading it would discard text that could not be saved to the current file.
    func switchStore(to newStore: QuickNoteStore, discardingUnsavedText: Bool = false) throws {
        guard newStore != store else { return }
        let hasUnsavedText: Bool
        if flushSave() {
            hasUnsavedText = false
        } else {
            let text = textView?.string ?? ""
            hasUnsavedText = !text.isEmpty && text != lastSavedText
        }

        let text: String
        if newStore.fileExists {
            text = try newStore.loadOrThrow()
            guard !hasUnsavedText || discardingUnsavedText else {
                throw QuickNoteSwitchError.unsavedText
            }
        } else {
            text = textView?.string ?? (try? store.loadOrThrow()) ?? ""
            if !text.isEmpty {
                try saveCoordinator.saveSync(text, to: newStore)
            }
        }

        store = newStore
        saveGeneration &+= 1
        loadFailed = false
        saveFailed = false
        if let textView, textView.string != text {
            setText(text)
        } else {
            lastSavedText = text
            currentStats = QuickNoteStats(text: text)
            renderStatus()
        }
        onTextSaved?(currentStats, newStore.modificationDate() ?? Date())
    }

    func toggle() {
        if let panel, panel.isVisible, panel.isKeyWindow, NSApp.isActive {
            dismiss(.userRequest)
        } else {
            show()
        }
    }

    func show() {
        // Get any open menu bar popover out of the way before we take focus.
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)

        let panel = ensurePanel()
        if panel.isVisible {
            focus()
            return
        }

        cancelSettlePresentation()
        previousApp = nil
        capturePreviousApp()
        syncFromDiskIfClean()
        // Rewrites the note if its file was deleted while it was hidden.
        if let textView, textView.string != lastSavedText { scheduleAutosave() }
        applyFrame(to: panel)

        activateAndFocus(panel)
        onVisibilityChange?(true)
        settlePresentation(attempt: 0)
    }

    func dismiss(_ reason: DismissReason) {
        guard let panel, panel.isVisible, !isHiding else { return }
        cancelSettlePresentation()
        isHiding = true
        flushSave()
        reportGeometryNow()
        panel.orderOut(nil)
        isPinnedForSession = false
        updatePinButton()
        isHiding = false
        onVisibilityChange?(false)

        if reason == .userRequest, let app = previousApp, !app.isTerminated {
            _ = app.activate(options: [])
        }
        previousApp = nil
    }

    /// Writes the note to disk immediately if it has unsaved changes.
    @discardableResult
    func flushSave() -> Bool {
        autosaveTask?.cancel()
        autosaveTask = nil

        guard !loadFailed else { return false }
        guard let textView else { return true }
        let text = textView.string
        guard text != lastSavedText else { return true }

        // Don't create an empty file just because the panel was opened and closed.
        if text.isEmpty && !store.fileExists {
            lastSavedText = text
            renderStatus()
            return true
        }

        saveGeneration &+= 1
        do {
            try saveCoordinator.saveSync(text, to: store)
            lastSavedText = text
            saveFailed = false
            currentStats = QuickNoteStats(text: text)
            renderStatus()
            onTextSaved?(currentStats, Date())
            return true
        } catch {
            saveFailed = true
            renderStatus()
            onSaveFailed?(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func copyNoteToPasteboard() -> Bool {
        let text = currentText()
        guard !text.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Resizes a visible panel (keeping its top-left corner) after the size was reset in settings.
    func resizeVisiblePanel(width: Double, height: Double) {
        guard let panel, panel.isVisible else { return }
        var frame = panel.frame
        let newSize = NSSize(width: CGFloat(width), height: CGFloat(height))
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize

        var target = Self.quickRect(frame)
        let screens = NSScreen.screens
        if !screens.isEmpty {
            let center = QuickNotePoint(x: target.midX, y: target.midY)
            let screenFrames = screens.map { Self.quickRect($0.frame) }
            let index = QuickNoteFrameGeometry.screenIndex(for: center, in: screenFrames) ?? 0
            let bounds = Self.quickRect(screens[index].visibleFrame)
            target = QuickNoteFrameGeometry.clamp(target, into: bounds)
        }

        isApplyingFrame = true
        panel.setFrame(Self.nsRect(target), display: true)
        isApplyingFrame = false
        // The origin moved to keep the top-left corner, so remember the new one.
        reportGeometryNow()
        updateTextViewMinHeight()
    }

    /// Saves, hides, and releases the panel and its observers.
    func tearDown() {
        cancelSettlePresentation()
        dismiss(.shutdown)
        flushSave()
        saveGeneration &+= 1
        geometryTask?.cancel()
        geometryTask = nil
        transientStatusTask?.cancel()
        transientStatusTask = nil
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        panel?.delegate = nil
        panel?.onRequestClose = nil
        panel?.onZoomIn = nil
        panel?.onZoomOut = nil
        panel?.onZoomReset = nil
        panel?.contentView = nil
        panel = nil
        textView = nil
        scrollView = nil
        statusLabel = nil
        pinButton = nil
        lastSavedText = nil
        isPinnedForSession = false
        loadFailed = false
    }

    // MARK: Presentation

    /// Brings an already visible panel back to the front and into keyboard focus.
    private func focus() {
        guard let panel else { return }
        cancelSettlePresentation()
        if previousApp == nil {
            capturePreviousApp()
        }
        activateAndFocus(panel)
        settlePresentation(attempt: 0)
    }

    private func activateAndFocus(_ panel: QuickNotePanel) {
        presentedAt = ProcessInfo.processInfo.systemUptime
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if let textView {
            panel.makeFirstResponder(textView)
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    private var isWithinPresentationGrace: Bool {
        ProcessInfo.processInfo.systemUptime - presentedAt < Self.presentationGrace
    }

    private func cancelSettlePresentation() {
        presentationGeneration &+= 1
        settleTask?.cancel()
        settleTask = nil
    }

    /// Re-checks focus once the activation race has settled; retries activation before giving up.
    private func settlePresentation(attempt: Int) {
        settleTask?.cancel()
        let generation = presentationGeneration
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.presentationGrace * 1000) + 30))
            guard !Task.isCancelled,
                  let self,
                  self.presentationGeneration == generation,
                  let panel = self.panel,
                  panel.isVisible,
                  !self.isHiding
            else { return }

            if panel.isKeyWindow {
                self.settleTask = nil
                return
            }

            if attempt < 2 {
                self.activateAndFocus(panel)
                self.settlePresentation(attempt: attempt + 1)
            } else if self.shouldDismissOnBlur {
                self.settleTask = nil
                self.dismiss(.focusLost)
            } else {
                self.settleTask = nil
            }
        }
    }

    private func capturePreviousApp() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        previousApp = app
    }

    private func handleFocusLoss() {
        guard shouldDismissOnBlur, !isHiding, !isWithinPresentationGrace,
              let panel, panel.isVisible
        else { return }
        dismiss(.focusLost)
    }

    private func handleEscape() {
        guard configuration.dismissOnEscape else { return }
        dismiss(.userRequest)
    }

    private func applyFrame(to panel: QuickNotePanel) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let mouse = NSEvent.mouseLocation
        let cursor = QuickNotePoint(x: Double(mouse.x), y: Double(mouse.y))
        let width = configuration.panelWidth
        let height = configuration.panelHeight
        let lastOrigin = configuration.lastOrigin

        var anchor = cursor
        if configuration.placement == .rememberLastPosition, let lastOrigin {
            anchor = QuickNotePoint(x: lastOrigin.x + width / 2, y: lastOrigin.y + height / 2)
        }

        let frames = screens.map { Self.quickRect($0.frame) }
        let index = QuickNoteFrameGeometry.screenIndex(for: anchor, in: frames) ?? 0
        let bounds = Self.quickRect(screens[index].visibleFrame)

        let target = QuickNoteFrameGeometry.frame(
            placement: configuration.placement,
            width: width,
            height: height,
            bounds: bounds,
            cursor: cursor,
            lastOrigin: lastOrigin
        )

        isApplyingFrame = true
        panel.setFrame(Self.nsRect(target), display: false)
        isApplyingFrame = false
        lastReportedFrame = target
        updateTextViewMinHeight()
    }

    // MARK: Text and persistence

    /// Picks up edits made to the note file outside dieuthyno, unless there are unsaved changes here.
    private func syncFromDiskIfClean() {
        guard let textView else { return }
        guard loadFailed || textView.string == lastSavedText else { return }

        if !store.fileExists {
            // Confirm whether the file is truly missing vs unreadable (e.g. parent permission error).
            do {
                _ = try store.loadOrThrow()
                let wasFailed = loadFailed
                loadFailed = false
                if !textView.string.isEmpty {
                    // The file was removed; rewrite it on the next save without clearing the editor.
                    lastSavedText = nil
                } else {
                    lastSavedText = ""
                }
                if wasFailed {
                    saveFailed = false
                    onTextSaved?(currentStats, Date())
                }
                renderStatus()
            } catch {
                loadFailed = true
                saveFailed = true
                renderStatus()
                onSaveFailed?(error.localizedDescription)
            }
            return
        }

        do {
            let onDisk = try store.loadOrThrow()
            let wasFailed = loadFailed
            loadFailed = false
            if onDisk != textView.string {
                setText(onDisk)
            } else if wasFailed {
                lastSavedText = onDisk
                saveFailed = false
                renderStatus()
            }
            if wasFailed {
                onTextSaved?(currentStats, store.modificationDate() ?? Date())
            }
        } catch {
            // Preserve editor text and lastSavedText; block autosave until the read issue is resolved.
            loadFailed = true
            saveFailed = true
            renderStatus()
            onSaveFailed?(error.localizedDescription)
        }
    }

    private func setText(_ text: String) {
        guard let textView else { return }
        textView.string = text
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        textView.needsDisplay = true
        lastSavedText = text
        loadFailed = false
        saveFailed = false
        currentStats = QuickNoteStats(text: text)
        renderStatus()
    }

    private func updatePlaceholder() {
        textView?.placeholder = loadFailed ? "Can't read the note file" : "Start typing…"
        textView?.needsDisplay = true
    }

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        !loadFailed
    }

    func textDidChange(_ notification: Notification) {
        guard let textView else { return }
        currentStats = QuickNoteStats(text: textView.string)
        renderStatus()
        scheduleAutosave()
    }

    private func scheduleAutosave() {
        guard !loadFailed else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled, let self else { return }
            await self.performAsyncAutosave()
        }
    }

    private func performAsyncAutosave() async {
        guard !loadFailed, let textView else { return }
        let text = textView.string
        guard text != lastSavedText else { return }

        let targetStore = store
        if text.isEmpty && !targetStore.fileExists {
            lastSavedText = text
            renderStatus()
            return
        }

        saveGeneration &+= 1
        let generation = saveGeneration

        do {
            try await saveCoordinator.saveAsync(text, to: targetStore)
            guard self.store == targetStore, self.saveGeneration == generation else { return }
            lastSavedText = text
            saveFailed = false
            let stats = (self.textView?.string == text) ? currentStats : QuickNoteStats(text: text)
            renderStatus()
            onTextSaved?(stats, Date())
        } catch {
            guard self.store == targetStore, self.saveGeneration == generation else { return }
            saveFailed = true
            renderStatus()
            onSaveFailed?(error.localizedDescription)
        }
    }

    // MARK: Geometry persistence

    func windowDidMove(_ notification: Notification) {
        noteGeometryChanged()
    }

    func windowDidResize(_ notification: Notification) {
        updateTextViewMinHeight()
        noteGeometryChanged()
    }

    func windowDidResignKey(_ notification: Notification) {
        handleFocusLoss()
    }

    private func noteGeometryChanged() {
        guard !isApplyingFrame, !isHiding, let panel, panel.isVisible else { return }
        geometryTask?.cancel()
        geometryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.geometryDelay)
            guard !Task.isCancelled else { return }
            self?.reportGeometryNow()
        }
    }

    private func reportGeometryNow() {
        geometryTask?.cancel()
        geometryTask = nil
        guard let panel else { return }
        let frame = Self.quickRect(panel.frame)
        guard frame != lastReportedFrame else { return }
        lastReportedFrame = frame
        onGeometryChange?(frame)
    }

    private func updateTextViewMinHeight() {
        guard let textView, let scrollView else { return }
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
    }

    private static func quickRect(_ rect: NSRect) -> QuickNoteRect {
        QuickNoteRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    private static func nsRect(_ rect: QuickNoteRect) -> NSRect {
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    // MARK: Actions

    @objc private func closeTapped(_ sender: Any?) {
        dismiss(.userRequest)
    }

    @objc private func pinTapped(_ sender: Any?) {
        isPinnedForSession.toggle()
        updatePinButton()
        flashStatus(isPinnedForSession ? "Pinned" : "Unpinned")
    }

    @objc private func copyTapped(_ sender: Any?) {
        if copyNoteToPasteboard() {
            flashStatus("Copied")
        } else {
            NSSound.beep()
        }
    }

    @objc private func clearTapped(_ sender: Any?) {
        guard let textView, !textView.string.isEmpty else { return }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        // Goes through the undo manager, so ⌘Z brings the note back.
        if textView.shouldChangeText(in: fullRange, replacementString: "") {
            textView.textStorage?.replaceCharacters(in: fullRange, with: "")
            textView.didChangeText()
            flashStatus("Cleared · ⌘Z to undo", duration: .milliseconds(2000))
        }
        textView.window?.makeFirstResponder(textView)
    }

    private func adjustFontSize(delta: Double) {
        setFontSize(configuration.fontSize + delta)
    }

    private func resetFontSize() {
        setFontSize(QuickNoteConfiguration.defaultFontSize)
    }

    private func setFontSize(_ targetSize: Double) {
        let clamped = QuickNoteConfiguration.clampFontSize(targetSize)
        if clamped != configuration.fontSize {
            configuration.fontSize = clamped
            applyFont()
            onFontSizeChange?(clamped)
        }
        flashStatus("\(Int(clamped.rounded())) pt")
    }

    private func updatePinButton() {
        guard let pinButton else { return }
        let symbolName = isPinnedForSession ? "pin.fill" : "pin"
        let tooltip = isPinnedForSession
            ? "Pinned — click to resume auto-hide"
            : "Pin note open (ignore focus loss)"
        pinButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) ?? NSImage()
        pinButton.contentTintColor = isPinnedForSession ? .controlAccentColor : .secondaryLabelColor
        pinButton.toolTip = tooltip
        pinButton.setAccessibilityLabel(tooltip)
    }

    private func flashStatus(_ message: String, duration: Duration = .milliseconds(1200)) {
        transientStatus = message
        renderStatus()
        transientStatusTask?.cancel()
        transientStatusTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.transientStatus = nil
            self?.renderStatus()
        }
    }

    // MARK: Status

    private func renderStatus() {
        guard let statusLabel else { return }
        let kind: StatusKind
        if loadFailed || saveFailed {
            kind = .failed
        } else if let textView, textView.string != lastSavedText {
            kind = .saving
        } else {
            kind = .saved
        }

        let prefix: String
        switch kind {
        case .saved: prefix = "Saved"
        case .saving: prefix = "Saving…"
        case .failed: prefix = loadFailed ? "Read failed" : "Save failed"
        }

        statusLabel.stringValue = "\(transientStatus ?? prefix) · \(currentStats.wordCountLabel)"
        statusLabel.textColor = kind == .failed ? .systemRed : .secondaryLabelColor
    }

    // MARK: View construction

    private func ensurePanel() -> QuickNotePanel {
        if let existing = self.panel { return existing }

        let size = NSSize(width: configuration.panelWidth, height: configuration.panelHeight)
        let newPanel = QuickNotePanel(contentRect: NSRect(origin: .zero, size: size))
        newPanel.delegate = self
        newPanel.onRequestClose = { [weak self] in
            self?.handleEscape()
        }
        newPanel.onZoomIn = { [weak self] in
            self?.adjustFontSize(delta: 1)
        }
        newPanel.onZoomOut = { [weak self] in
            self?.adjustFontSize(delta: -1)
        }
        newPanel.onZoomReset = { [weak self] in
            self?.resetFontSize()
        }
        newPanel.contentMinSize = NSSize(
            width: QuickNoteConfiguration.minPanelWidth,
            height: QuickNoteConfiguration.minPanelHeight
        )
        newPanel.contentMaxSize = NSSize(
            width: QuickNoteConfiguration.maxPanelWidth,
            height: QuickNoteConfiguration.maxPanelHeight
        )
        newPanel.contentView = buildContentView()
        self.panel = newPanel

        newPanel.contentView?.layoutSubtreeIfNeeded()
        updateTextViewMinHeight()
        do {
            let loaded = try store.loadOrThrow()
            setText(loaded)
        } catch {
            loadFailed = true
            saveFailed = true
            renderStatus()
            onSaveFailed?(error.localizedDescription)
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleFocusLoss()
            }
        }
        return newPanel
    }

    private func buildContentView() -> NSView {
        let backdrop = QuickNoteBackdropView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Self.cornerRadius
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 0.5
        backdrop.updateBorder()

        let header = buildHeader()
        header.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let scroll = buildScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false

        backdrop.addSubview(header)
        backdrop.addSubview(separator)
        backdrop.addSubview(scroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: backdrop.topAnchor),
            header.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        return backdrop
    }

    private func buildHeader() -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let title = NSTextField(labelWithString: "Quick Note")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let status = NSTextField(labelWithString: "")
        status.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.translatesAutoresizingMaskIntoConstraints = false
        self.statusLabel = status

        let pill = QuickNotePillView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(status)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            status.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
            status.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
            status.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2)
        ])
        pill.setContentHuggingPriority(.required, for: .horizontal)
        pill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let pin = makeIconButton(
            symbolName: "pin",
            tooltip: "Pin note open (ignore focus loss)",
            action: #selector(pinTapped(_:))
        )
        self.pinButton = pin
        updatePinButton()

        let copy = makeIconButton(symbolName: "doc.on.doc", tooltip: "Copy note", action: #selector(copyTapped(_:)))
        let clear = makeIconButton(symbolName: "trash", tooltip: "Clear note", action: #selector(clearTapped(_:)))
        let close = makeIconButton(symbolName: "xmark", tooltip: "Close and save", action: #selector(closeTapped(_:)))
        close.keyEquivalent = "w"
        close.keyEquivalentModifierMask = .command

        let stack = NSStackView(views: [icon, title, pill, pin, copy, clear, close])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 8)
        stack.setCustomSpacing(10, after: title)
        return stack
    }

    private func makeIconButton(symbolName: String, tooltip: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
        return button
    }

    private func buildScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        // Explicit TextKit 1 stack: predictable plain-text editing with full undo support.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: NSSize(width: CGFloat(configuration.panelWidth), height: .greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = QuickNoteTextView(
            frame: NSRect(x: 0, y: 0, width: CGFloat(configuration.panelWidth), height: CGFloat(configuration.panelHeight)),
            textContainer: container
        )
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textView.delegate = self
        textView.onEscape = { [weak self] in
            self?.handleEscape()
        }
        textView.placeholder = "Start typing…"
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 8, height: 8)

        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.setAccessibilityLabel("Quick note")

        scroll.documentView = textView
        self.textView = textView
        self.scrollView = scroll
        applyFont()
        return scroll
    }

    private func applyFont() {
        guard let textView else { return }
        let size = CGFloat(configuration.fontSize)
        let font: NSFont = configuration.useMonospaceFont
            ? .monospacedSystemFont(ofSize: size, weight: .regular)
            : .systemFont(ofSize: size)
        textView.font = font
        textView.typingAttributes[.font] = font
        textView.typingAttributes[.foregroundColor] = NSColor.labelColor
        textView.needsDisplay = true
    }
}
