import AppKit
import Foundation
import DieuthynoCore
import UniformTypeIdentifiers

/// Resolves icons, launches macOS apps / system sharing services, and handles app picking
/// for File Shelf Quick Send actions.
@MainActor
final class FileShelfQuickActionExecutor: NSObject, NSSharingServiceDelegate, NSSharingServicePickerDelegate {
    private static let airDropAppPath = "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"
    private static let messagesBundleID = "com.apple.MobileSMS"
    private static let mailBundleID = "com.apple.mail"
    private static let tempCleanupGraceDelay: Duration = .seconds(60)
    private static let sharingServiceFallbackTimeout: Duration = .seconds(180)

    private var iconCache: [String: NSImage] = [:]
    private var activeServices: [ObjectIdentifier: ActiveSharingContext] = [:]
    private var activePickers: [ObjectIdentifier: PickerContext] = [:]

    private final class ActiveSharingContext {
        let service: NSSharingService
        let onFinish: (@MainActor @Sendable () -> Void)?
        var timeoutTask: Task<Void, Never>?

        init(service: NSSharingService, onFinish: (@MainActor @Sendable () -> Void)?) {
            self.service = service
            self.onFinish = onFinish
        }
    }

    private final class PickerContext {
        let picker: NSSharingServicePicker
        let onFinish: (@MainActor @Sendable () -> Void)?
        var didSelectService = false

        init(picker: NSSharingServicePicker, onFinish: (@MainActor @Sendable () -> Void)?) {
            self.picker = picker
            self.onFinish = onFinish
        }
    }

    // MARK: - Icon Resolution

    func icon(for action: ShelfQuickAction, size: CGFloat = 32) -> NSImage {
        let cacheKey = "\(action.id)@\(Int(size.rounded()))"
        if let cached = iconCache[cacheKey] {
            return cached
        }

        let resolved: NSImage
        switch action.kind {
        case .airDrop:
            resolved = resolveAirDropIcon(size: size)

        case .messages:
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.messagesBundleID) {
                resolved = resizedIcon(NSWorkspace.shared.icon(forFile: appURL.path), size: size)
            } else if let serviceImage = NSSharingService(named: .composeMessage)?.image, !serviceImage.isTemplate {
                resolved = resizedIcon(serviceImage, size: size)
            } else {
                resolved = makeSquircleBadgeIcon(
                    symbolName: "message.fill",
                    topColor: NSColor(calibratedRed: 0.36, green: 0.90, blue: 0.42, alpha: 1),
                    bottomColor: NSColor(calibratedRed: 0.14, green: 0.76, blue: 0.27, alpha: 1),
                    symbolColor: .white,
                    size: size
                )
            }

        case .mail:
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.mailBundleID) {
                resolved = resizedIcon(NSWorkspace.shared.icon(forFile: appURL.path), size: size)
            } else if let serviceImage = NSSharingService(named: .composeEmail)?.image, !serviceImage.isTemplate {
                resolved = resizedIcon(serviceImage, size: size)
            } else {
                resolved = makeSquircleBadgeIcon(
                    symbolName: "envelope.fill",
                    topColor: NSColor(calibratedRed: 0.24, green: 0.68, blue: 1.0, alpha: 1),
                    bottomColor: NSColor(calibratedRed: 0.08, green: 0.46, blue: 0.95, alpha: 1),
                    symbolColor: .white,
                    size: size
                )
            }

        case .shareSheet:
            resolved = makeSquircleBadgeIcon(
                symbolName: "square.and.arrow.up",
                topColor: NSColor(calibratedRed: 0.24, green: 0.64, blue: 1.0, alpha: 1),
                bottomColor: NSColor(calibratedRed: 0.07, green: 0.43, blue: 0.94, alpha: 1),
                symbolColor: .white,
                size: size
            )

        case .copyToClipboard:
            resolved = makeSquircleBadgeIcon(
                symbolName: "doc.on.doc.fill",
                topColor: NSColor(calibratedRed: 0.47, green: 0.52, blue: 0.98, alpha: 1),
                bottomColor: NSColor(calibratedRed: 0.31, green: 0.36, blue: 0.88, alpha: 1),
                symbolColor: .white,
                size: size
            )

        case .application(let bundleIdentifier, let appPath, _):
            if let appURL = resolveApplicationURL(bundleIdentifier: bundleIdentifier, appPath: appPath) {
                resolved = resizedIcon(NSWorkspace.shared.icon(forFile: appURL.path), size: size)
            } else {
                resolved = makeSquircleBadgeIcon(
                    symbolName: "app.dashed",
                    topColor: NSColor(calibratedWhite: 0.48, alpha: 1),
                    bottomColor: NSColor(calibratedWhite: 0.34, alpha: 1),
                    symbolColor: .white,
                    size: size
                )
            }
        }

        iconCache[cacheKey] = resolved
        return resolved
    }

    func clearIconCache() {
        iconCache.removeAll()
    }

    // MARK: - Action Execution

    /// Sends `urls` to `action`. Returns `true` if the action was dispatched successfully.
    ///
    /// `onTemporaryFilesDone` is invoked once the receiving service or app has had time to read
    /// any materialized temporary files (once something else is copied for pasteboard, on `NSSharingServiceDelegate`
    /// completion for AirDrop/Messages/Mail, or after a safe grace delay for `NSWorkspace.open`).
    @discardableResult
    func perform(
        _ action: ShelfQuickAction,
        urls: [URL],
        anchorView: NSView?,
        onTemporaryFilesDone: (@MainActor @Sendable () -> Void)? = nil
    ) -> Bool {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            onTemporaryFilesDone?()
            return false
        }

        switch action.kind {
        case .airDrop:
            return performSharingService(
                named: .sendViaAirDrop,
                items: existing,
                fallbackBundleID: nil,
                onTemporaryFilesDone: onTemporaryFilesDone
            )

        case .messages:
            return performSharingService(
                named: .composeMessage,
                items: existing,
                fallbackBundleID: Self.messagesBundleID,
                onTemporaryFilesDone: onTemporaryFilesDone
            )

        case .mail:
            return performSharingService(
                named: .composeEmail,
                items: existing,
                fallbackBundleID: Self.mailBundleID,
                onTemporaryFilesDone: onTemporaryFilesDone
            )

        case .shareSheet:
            guard let anchorView else {
                NSSound.beep()
                onTemporaryFilesDone?()
                return false
            }
            let picker = NSSharingServicePicker(items: existing)
            picker.delegate = self
            let key = ObjectIdentifier(picker)
            activePickers[key] = PickerContext(picker: picker, onFinish: onTemporaryFilesDone)
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
            return true

        case .copyToClipboard:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let wrote = pasteboard.writeObjects(existing as [NSURL])
            if let onTemporaryFilesDone {
                if wrote {
                    cleanUpOncePasteboardChanges(pasteboard, onTemporaryFilesDone)
                } else {
                    onTemporaryFilesDone()
                }
            }
            return wrote

        case .application(let bundleIdentifier, let appPath, _):
            guard let appURL = resolveApplicationURL(bundleIdentifier: bundleIdentifier, appPath: appPath) else {
                NSSound.beep()
                onTemporaryFilesDone?()
                return false
            }
            return openFiles(existing, withApplicationAt: appURL, onTemporaryFilesDone: onTemporaryFilesDone)
        }
    }

    // MARK: - App Picker

    /// Opens an `NSOpenPanel` pointed at `/Applications` so the user can add any installed app.
    static func pickApplicationsViaOpenPanel() -> [ShelfQuickAction] {
        let panel = NSOpenPanel()
        panel.title = "Add Quick Send Applications"
        panel.message = "Choose one or more apps to add to the File Shelf Quick Send dock."
        panel.prompt = "Add"
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            return []
        }

        return panel.urls.compactMap { makeApplicationAction(from: $0) }
    }

    static func makeApplicationAction(from appURL: URL) -> ShelfQuickAction? {
        let standardized = appURL.standardizedFileURL
        guard standardized.isFileURL else { return nil }
        let bundle = Bundle(url: standardized)
        let bundleID = bundle?.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let localizedName = (try? standardized.resourceValues(forKeys: [.localizedNameKey]).localizedName)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? standardized.deletingPathExtension().lastPathComponent
        let cleanName = localizedName.hasSuffix(".app")
            ? String(localizedName.dropLast(4))
            : localizedName

        guard !bundleID.isEmpty || !standardized.path.isEmpty else { return nil }
        return ShelfQuickAction.application(
            bundleIdentifier: bundleID,
            appPath: standardized.path,
            displayName: cleanName
        )
    }

    // MARK: - NSSharingServiceDelegate

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        finishSharingService(sharingService)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        finishSharingService(sharingService)
    }

    // MARK: - NSSharingServicePickerDelegate

    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        MainActor.assumeIsolated {
            let key = ObjectIdentifier(sharingServicePicker)
            guard let context = activePickers.removeValue(forKey: key) else { return }
            if let service {
                context.didSelectService = true
                trackSharingService(service, onTemporaryFilesDone: context.onFinish)
            } else {
                context.onFinish?()
            }
        }
    }

    // MARK: - Private Helpers

    private func performSharingService(
        named name: NSSharingService.Name,
        items: [URL],
        fallbackBundleID: String?,
        onTemporaryFilesDone: (@MainActor @Sendable () -> Void)?
    ) -> Bool {
        if let service = NSSharingService(named: name), service.canPerform(withItems: items) {
            trackSharingService(service, onTemporaryFilesDone: onTemporaryFilesDone)
            service.perform(withItems: items)
            return true
        }

        if let fallbackBundleID,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: fallbackBundleID)
        {
            return openFiles(items, withApplicationAt: appURL, onTemporaryFilesDone: onTemporaryFilesDone)
        }

        NSSound.beep()
        onTemporaryFilesDone?()
        return false
    }

    private func trackSharingService(
        _ service: NSSharingService,
        onTemporaryFilesDone: (@MainActor @Sendable () -> Void)?
    ) {
        service.delegate = self
        let key = ObjectIdentifier(service)
        let context = ActiveSharingContext(service: service, onFinish: onTemporaryFilesDone)
        context.timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.sharingServiceFallbackTimeout)
            guard !Task.isCancelled, let self else { return }
            self.finishSharingService(service)
        }
        activeServices[key] = context
    }

    private func finishSharingService(_ service: NSSharingService) {
        let key = ObjectIdentifier(service)
        guard let context = activeServices.removeValue(forKey: key) else { return }
        context.timeoutTask?.cancel()
        context.timeoutTask = nil
        if let onFinish = context.onFinish {
            scheduleGracefulCleanup(onFinish)
        }
    }

    private func openFiles(
        _ urls: [URL],
        withApplicationAt appURL: URL,
        onTemporaryFilesDone: (@MainActor @Sendable () -> Void)?
    ) -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, _ in
            guard let onTemporaryFilesDone else { return }
            Task { @MainActor [weak self] in
                self?.scheduleGracefulCleanup(onTemporaryFilesDone)
            }
        }
        return true
    }

    /// Only the file URL is on the pasteboard, so the file has to stay until something else is copied.
    private func cleanUpOncePasteboardChanges(
        _ pasteboard: NSPasteboard,
        _ cleanup: @escaping @MainActor @Sendable () -> Void
    ) {
        let changeCount = pasteboard.changeCount
        Task { @MainActor in
            while pasteboard.changeCount == changeCount {
                try? await Task.sleep(for: Self.tempCleanupGraceDelay)
            }
            // A paste started just before the change may still be reading the file.
            scheduleGracefulCleanup(cleanup)
        }
    }

    private func scheduleGracefulCleanup(_ cleanup: @escaping @MainActor @Sendable () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: Self.tempCleanupGraceDelay)
            cleanup()
        }
    }

    private func resolveApplicationURL(bundleIdentifier: String, appPath: String?) -> URL? {
        let trimmedBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundle.isEmpty,
           let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmedBundle)
        {
            return resolved
        }
        if let appPath, !appPath.isEmpty, FileManager.default.fileExists(atPath: appPath) {
            return URL(fileURLWithPath: appPath)
        }
        return nil
    }

    private func resolveAirDropIcon(size: CGFloat) -> NSImage {
        if FileManager.default.fileExists(atPath: Self.airDropAppPath) {
            return resizedIcon(NSWorkspace.shared.icon(forFile: Self.airDropAppPath), size: size)
        }
        if let serviceImage = NSSharingService(named: .sendViaAirDrop)?.image, !serviceImage.isTemplate {
            return resizedIcon(serviceImage, size: size)
        }
        return makeSquircleBadgeIcon(
            symbolName: "airdrop",
            topColor: .white,
            bottomColor: NSColor(calibratedWhite: 0.94, alpha: 1),
            symbolColor: NSColor(calibratedRed: 0.06, green: 0.48, blue: 1.0, alpha: 1),
            size: size
        )
    }

    private func resizedIcon(_ image: NSImage, size: CGFloat) -> NSImage {
        let copy = (image.copy() as? NSImage) ?? image
        copy.size = NSSize(width: size, height: size)
        return copy
    }

    private func makeSquircleBadgeIcon(
        symbolName: String,
        topColor: NSColor,
        bottomColor: NSColor,
        symbolColor: NSColor,
        size: CGFloat
    ) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            let inset = max(1, bounds.width * 0.06)
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let cornerRadius = rect.width * 0.24
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

            if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
                gradient.draw(in: path, angle: -90)
            } else {
                topColor.setFill()
                path.fill()
            }

            let symbolConfig = NSImage.SymbolConfiguration(pointSize: rect.width * 0.50, weight: .semibold)
            if let rawSymbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            {
                let tinted = NSImage(size: rawSymbol.size, flipped: false) { symbolBounds in
                    rawSymbol.draw(
                        in: symbolBounds,
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                    symbolColor.setFill()
                    symbolBounds.fill(using: .sourceAtop)
                    return true
                }

                let drawRect = NSRect(
                    x: rect.midX - tinted.size.width / 2,
                    y: rect.midY - tinted.size.height / 2,
                    width: tinted.size.width,
                    height: tinted.size.height
                )
                tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
    }
}
