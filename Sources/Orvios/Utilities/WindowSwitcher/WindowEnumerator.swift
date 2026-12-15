import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import OrviosCore
import ScreenCaptureKit

/// Snapshot pairing a pure-Swift `SwitcherWindowItem` with its live `AXUIElement` handle (when available).
public struct EnumeratedWindow {
    public let item: SwitcherWindowItem
    public let axWindow: AXUIElement?
    public let frame: CGRect?

    public init(item: SwitcherWindowItem, axWindow: AXUIElement?, frame: CGRect?) {
        self.item = item
        self.axWindow = axWindow
        self.frame = frame
    }
}

/// Enumerates macOS windows across Spaces and displays by combining `CGWindowListCopyWindowInfo`,
/// `NSWorkspace.runningApplications`, and `AXUIElement`, executes window/app actions, and captures
/// optional opt-in ScreenCaptureKit previews.
@MainActor
public final class WindowEnumerator {
    public struct ThumbnailRequest: Sendable {
        public let windowID: CGWindowID
        public let frame: CGRect?

        public init(windowID: CGWindowID, frame: CGRect?) {
            self.windowID = windowID
            self.frame = frame
        }
    }

    private static let axMessagingTimeout: Float = 0.2
    private static let thumbnailCacheTTL: Double = 10.0
    private static let maxCachedThumbnails = 48

    private struct ThumbnailCacheKey: Hashable, Sendable {
        let windowID: CGWindowID
        let x: Int
        let y: Int
        let width: Int
        let height: Int

        init(windowID: CGWindowID, frame: CGRect?) {
            self.windowID = windowID
            if let frame,
               frame.origin.x.isFinite,
               frame.origin.y.isFinite,
               frame.size.width.isFinite,
               frame.size.height.isFinite {
                self.x = Int(frame.origin.x.rounded())
                self.y = Int(frame.origin.y.rounded())
                self.width = Int(frame.size.width.rounded())
                self.height = Int(frame.size.height.rounded())
            } else {
                self.x = 0
                self.y = 0
                self.width = 0
                self.height = 0
            }
        }
    }

    private struct CachedThumbnail {
        let image: NSImage
        let capturedAtUptime: Double
    }

    private struct CapturedThumbnailFrame: Sendable {
        let windowID: CGWindowID
        let key: ThumbnailCacheKey
        let cgImage: CGImage
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    private var thumbnailCache: [ThumbnailCacheKey: CachedThumbnail] = [:]

    private typealias AXUIElementGetWindowFunc = @convention(c) (
        UnsafeRawPointer,
        UnsafeMutablePointer<CGWindowID>
    ) -> Int32

    private nonisolated static let axUIElementGetWindow: AXUIElementGetWindowFunc? = {
        // RTLD_DEFAULT is `((void *)-2)` on Darwin; Swift's Clang importer does not export the C macro.
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFunc.self)
    }()

    private struct CGWindowRecord {
        let windowID: CGWindowID
        let pid: pid_t
        let title: String?
        let bounds: CGRect
        let isOnScreen: Bool
        let zOrderIndex: Int
    }

    private struct DisplayGeometry {
        let displayID: UInt32
        let quartzRect: WindowRect
    }

    public init() {}

    // MARK: - Screen Recording Permission (Opt-in Thumbnails)

    /// Non-prompting preflight check for macOS Screen Recording permission.
    public static var hasScreenRecordingPermission: Bool {
        ScreenRecordingPermissionManager.preflight()
    }

    /// Explicitly prompts macOS for Screen Recording permission. Only call in response to a user action.
    @MainActor
    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        ScreenRecordingPermissionManager.shared.requestAccess()
    }

    /// Opens System Settings directly to Privacy & Security -> Screen & System Audio Recording.
    public static func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Active Display & App Icon Helpers

    /// Returns the `CGDirectDisplayID` of the display currently containing the mouse cursor,
    /// falling back to `NSScreen.main`.
    public func activeDisplayID() -> UInt32? {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return Self.displayID(for: screen)
        }
        if let main = NSScreen.main {
            return Self.displayID(for: main)
        }
        return NSScreen.screens.first.flatMap { Self.displayID(for: $0) }
    }

    /// Returns the `NSImage` application icon for `pid`, falling back to a generic application icon.
    public func appIcon(for pid: pid_t) -> NSImage {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            return icon
        }
        if let fallback = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) {
            return fallback
        }
        return NSImage(size: NSSize(width: 32, height: 32))
    }

    /// Resolves a stable `SwitcherWindowItem.id` for the focused window of `pid` (if accessible).
    /// Used by `WindowSwitcherUtility` on app activation notifications to keep MRU order accurate.
    public func focusedWindowItemID(for pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        let focused = copyElementAttribute(kAXFocusedWindowAttribute as CFString, from: appElement)
            ?? copyElementAttribute(kAXMainWindowAttribute as CFString, from: appElement)
        guard let focused else { return nil }
        AXUIElementSetMessagingTimeout(focused, Self.axMessagingTimeout)
        if let wid = Self.windowID(for: focused) {
            return Self.itemID(forWindowID: wid)
        }
        return nil
    }

    // MARK: - Enumeration

    /// Enumerates all regular application windows across Spaces and displays.
    public func enumerateWindows() -> [EnumeratedWindow] {
        let cgRecords = fetchCGWindowRecords()
        var cgRecordsByID: [CGWindowID: CGWindowRecord] = [:]
        var cgRecordsByPID: [pid_t: [CGWindowRecord]] = [:]
        for record in cgRecords {
            cgRecordsByID[record.windowID] = record
            cgRecordsByPID[record.pid, default: []].append(record)
        }

        let displays = currentDisplayGeometries()
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }

        var results: [EnumeratedWindow] = []
        var matchedWindowIDs: Set<CGWindowID> = []

        for app in regularApps {
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            let appName = app.localizedName ?? bundleID ?? "App"
            let isHidden = app.isHidden
            let appCGRecords = cgRecordsByPID[pid] ?? []

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeout)
            let axWindows = copyWindowArrayAttribute(kAXWindowsAttribute as CFString, from: appElement)

            for (axIndex, axWindow) in axWindows.enumerated() {
                AXUIElementSetMessagingTimeout(axWindow, Self.axMessagingTimeout)
                guard shouldIncludeAXWindow(axWindow) else { continue }

                let isMinimized = copyBoolAttribute(kAXMinimizedAttribute as CFString, from: axWindow) ?? false
                let axFrame = frame(of: axWindow)

                // Skip tiny non-minimized helper windows (e.g. invisible popovers or tooltips).
                if !isMinimized, let axFrame, (axFrame.width < 50 || axFrame.height < 50) {
                    continue
                }

                let axTitle = copyStringAttribute(kAXTitleAttribute as CFString, from: axWindow) ?? ""

                // Resolve CGWindowID via runtime dlsym(_AXUIElementGetWindow), falling back to
                // title/frame matching against CGWindowList records for this PID.
                let directWID = Self.windowID(for: axWindow)
                let matchedCG: CGWindowRecord?
                if let directWID, let record = cgRecordsByID[directWID] {
                    matchedCG = record
                } else {
                    matchedCG = fallbackMatchCGWindow(
                        axTitle: axTitle,
                        axFrame: axFrame,
                        candidates: appCGRecords,
                        alreadyMatched: matchedWindowIDs
                    )
                }

                let resolvedWID = directWID ?? matchedCG?.windowID

                if let wid = resolvedWID {
                    matchedWindowIDs.insert(wid)
                }

                let effectiveBounds = matchedCG?.bounds ?? axFrame
                let title = !axTitle.isEmpty ? axTitle : (matchedCG?.title ?? "")
                let zOrder = matchedCG?.zOrderIndex ?? Int.max

                // AX `kAXWindowsAttribute` returns current-Space, minimized, and hidden windows.
                let isOnCurrentSpace: Bool
                if let matchedCG {
                    isOnCurrentSpace = matchedCG.isOnScreen || isMinimized || isHidden
                } else {
                    isOnCurrentSpace = true
                }

                let resolvedDisplayID = effectiveBounds.flatMap { self.displayID(forQuartzRect: $0, displays: displays) }
                let id = resolvedWID.map(Self.itemID(forWindowID:)) ?? "ax:\(pid):\(axIndex):\(title)"

                let item = SwitcherWindowItem(
                    id: id,
                    windowID: resolvedWID,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    title: title,
                    isMinimized: isMinimized,
                    isHidden: isHidden,
                    isOnCurrentSpace: isOnCurrentSpace,
                    displayID: resolvedDisplayID,
                    zOrderIndex: zOrder,
                    lastActivatedAt: 0
                )
                results.append(EnumeratedWindow(item: item, axWindow: axWindow, frame: effectiveBounds))
            }

            // Include remaining unmatched CGWindowList entries for this regular app (e.g. windows
            // living on other macOS Spaces that AX `kAXWindowsAttribute` does not return).
            for record in appCGRecords where !matchedWindowIDs.contains(record.windowID) {
                guard record.bounds.width >= 50, record.bounds.height >= 50 else { continue }
                matchedWindowIDs.insert(record.windowID)

                let displayID = displayID(forQuartzRect: record.bounds, displays: displays)
                let item = SwitcherWindowItem(
                    id: Self.itemID(forWindowID: record.windowID),
                    windowID: record.windowID,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    title: record.title ?? "",
                    isMinimized: false,
                    isHidden: isHidden,
                    isOnCurrentSpace: record.isOnScreen,
                    displayID: displayID,
                    zOrderIndex: record.zOrderIndex,
                    lastActivatedAt: 0
                )
                results.append(EnumeratedWindow(item: item, axWindow: nil, frame: record.bounds))
            }
        }

        return results
    }

    // MARK: - Window & App Actions

    /// Un-minimizes the window if minimized, unhides the owning app if hidden, raises the window,
    /// and activates the application.
    public func activate(window item: SwitcherWindowItem, axWindow: AXUIElement? = nil) {
        let app = NSRunningApplication(processIdentifier: item.pid)

        if item.isHidden || app?.isHidden == true {
            _ = app?.unhide()
        }

        let targetAX = axWindow ?? findAXWindow(for: item)
        if let targetAX {
            AXUIElementSetMessagingTimeout(targetAX, Self.axMessagingTimeout)
            let currentlyMinimized = copyBoolAttribute(kAXMinimizedAttribute as CFString, from: targetAX) ?? item.isMinimized
            if currentlyMinimized {
                AXUIElementSetAttributeValue(targetAX, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(targetAX, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(targetAX, kAXRaiseAction as CFString)
        }

        _ = app?.activate()

        // If the window lived on another Space (no live AX handle yet), raise it once macOS switches Spaces.
        if targetAX == nil, item.windowID != nil {
            let itemCopy = item
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard let self, let resolved = self.findAXWindow(for: itemCopy) else { return }
                AXUIElementSetMessagingTimeout(resolved, Self.axMessagingTimeout)
                AXUIElementSetAttributeValue(resolved, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(resolved, kAXRaiseAction as CFString)
            }
        }
    }

    /// Presses the window's Accessibility close button (`kAXCloseButtonAttribute`).
    @discardableResult
    public func close(window item: SwitcherWindowItem, axWindow: AXUIElement? = nil) -> Bool {
        guard let targetAX = axWindow ?? findAXWindow(for: item) else {
            return false
        }
        AXUIElementSetMessagingTimeout(targetAX, Self.axMessagingTimeout)
        guard let closeButton = copyElementAttribute(kAXCloseButtonAttribute as CFString, from: targetAX) else {
            return false
        }
        AXUIElementSetMessagingTimeout(closeButton, Self.axMessagingTimeout)
        return AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success
    }

    /// Toggles `kAXMinimizedAttribute` on the target window. Returns the new minimized state if successful.
    public func toggleMinimize(window item: SwitcherWindowItem, axWindow: AXUIElement? = nil) -> Bool? {
        guard let targetAX = axWindow ?? findAXWindow(for: item) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(targetAX, Self.axMessagingTimeout)
        let currentlyMinimized = copyBoolAttribute(kAXMinimizedAttribute as CFString, from: targetAX) ?? item.isMinimized
        let nextValue = !currentlyMinimized
        let cfValue: CFBoolean = nextValue ? kCFBooleanTrue : kCFBooleanFalse
        guard AXUIElementSetAttributeValue(targetAX, kAXMinimizedAttribute as CFString, cfValue) == .success else {
            return nil
        }
        return nextValue
    }

    /// Convenience wrapper matching `minimize(window:)` returning whether toggling succeeded.
    @discardableResult
    public func minimize(window item: SwitcherWindowItem, axWindow: AXUIElement? = nil) -> Bool {
        toggleMinimize(window: item, axWindow: axWindow) != nil
    }

    /// Hides the application owning `pid`.
    @discardableResult
    public func hideApp(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.hide() ?? false
    }

    /// Requests graceful termination of the application owning `pid`.
    @discardableResult
    public func quitApp(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
    }

    // MARK: - Optional ScreenCaptureKit Thumbnails

    /// Returns any fresh in-memory cached thumbnails matching `(windowID, frame)`.
    public func cachedThumbnails(for requests: [ThumbnailRequest]) -> [CGWindowID: NSImage] {
        let now = ProcessInfo.processInfo.systemUptime
        pruneExpiredThumbnails(now: now)

        var hits: [CGWindowID: NSImage] = [:]
        for request in requests.prefix(24) {
            let key = ThumbnailCacheKey(windowID: request.windowID, frame: request.frame)
            if let entry = thumbnailCache[key] {
                hits[request.windowID] = entry.image
            }
        }
        return hits
    }

    /// Progressively captures scaled preview thumbnails off `@MainActor` using a bounded concurrent
    /// `TaskGroup` (max 6 concurrent captures), skipping fresh cache hits and streaming each image
    /// back on `@MainActor` as it completes.
    ///
    /// Strictly guarded by `ScreenRecordingPermissionManager.preflight()` before touching `SCShareableContent`
    /// so macOS never triggers an unrequested Screen Recording permission dialog.
    public func streamThumbnails(
        for requests: [ThumbnailRequest],
        maxWidth: Int = 360,
        onThumbnail: @escaping @MainActor @Sendable (CGWindowID, NSImage) -> Void
    ) async {
        guard !requests.isEmpty, ScreenRecordingPermissionManager.preflight() else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        pruneExpiredThumbnails(now: now)

        let cappedRequests = Array(requests.prefix(24))
        var missingRequests: [ThumbnailRequest] = []
        missingRequests.reserveCapacity(cappedRequests.count)

        for request in cappedRequests {
            let key = ThumbnailCacheKey(windowID: request.windowID, frame: request.frame)
            if thumbnailCache[key] == nil {
                missingRequests.append(request)
            }
        }

        guard !missingRequests.isEmpty else {
            return
        }

        await Self.captureThumbnailsConcurrent(
            requests: missingRequests,
            maxWidth: maxWidth,
            maxConcurrency: 6
        ) { [weak self] captured in
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                let image = NSImage(
                    cgImage: captured.cgImage,
                    size: NSSize(width: captured.pixelWidth, height: captured.pixelHeight)
                )
                self.storeCachedThumbnail(image, for: captured.key)
                onThumbnail(captured.windowID, image)
            }
        }
    }

    @MainActor
    private final class ThumbnailCollector {
        var thumbnails: [CGWindowID: NSImage]

        init(_ initial: [CGWindowID: NSImage]) {
            self.thumbnails = initial
        }
    }

    /// Captures scaled preview thumbnails for the given `windowIDs` using ScreenCaptureKit.
    ///
    /// Strictly guarded by `ScreenRecordingPermissionManager.preflight()` before touching `SCShareableContent`
    /// so macOS never triggers an unrequested Screen Recording permission dialog.
    public func captureThumbnails(
        for windowIDs: [CGWindowID],
        maxWidth: Int = 360
    ) async -> [CGWindowID: NSImage] {
        let requests = windowIDs.map { ThumbnailRequest(windowID: $0, frame: nil) }
        let collector = ThumbnailCollector(cachedThumbnails(for: requests))
        await streamThumbnails(for: requests, maxWidth: maxWidth) { windowID, image in
            collector.thumbnails[windowID] = image
        }
        return collector.thumbnails
    }

    private func pruneExpiredThumbnails(now: Double) {
        thumbnailCache = thumbnailCache.filter { _, entry in
            (now - entry.capturedAtUptime) <= Self.thumbnailCacheTTL
        }
    }

    private func storeCachedThumbnail(_ image: NSImage, for key: ThumbnailCacheKey) {
        let now = ProcessInfo.processInfo.systemUptime
        thumbnailCache[key] = CachedThumbnail(image: image, capturedAtUptime: now)
        if thumbnailCache.count > Self.maxCachedThumbnails {
            let excess = thumbnailCache.count - Self.maxCachedThumbnails
            let oldestKeys = thumbnailCache
                .sorted { $0.value.capturedAtUptime < $1.value.capturedAtUptime }
                .prefix(excess)
                .map(\.key)
            for oldKey in oldestKeys {
                thumbnailCache.removeValue(forKey: oldKey)
            }
        }
    }

    private nonisolated static func captureThumbnailsConcurrent(
        requests: [ThumbnailRequest],
        maxWidth: Int,
        maxConcurrency: Int,
        onCaptured: @escaping @Sendable (CapturedThumbnailFrame) async -> Void
    ) async {
        guard !requests.isEmpty, ScreenRecordingPermissionManager.preflight() else {
            return
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            return
        }

        guard !Task.isCancelled else { return }

        let requestedSet = Set(requests.map(\.windowID))
        var windowsByID: [CGWindowID: UncheckedSendableBox<SCWindow>] = [:]
        for scWindow in content.windows where requestedSet.contains(scWindow.windowID) {
            windowsByID[scWindow.windowID] = UncheckedSendableBox(value: scWindow)
        }

        let clampedMaxWidth = max(64, min(maxWidth, 640))
        let maxHeight = max(48, Int((Double(clampedMaxWidth) * 0.68).rounded()))

        struct CaptureJob: Sendable {
            let windowID: CGWindowID
            let key: ThumbnailCacheKey
            let windowBox: UncheckedSendableBox<SCWindow>
        }

        var jobs: [CaptureJob] = []
        jobs.reserveCapacity(requests.count)
        for request in requests {
            guard let windowBox = windowsByID[request.windowID] else { continue }
            let key = ThumbnailCacheKey(windowID: request.windowID, frame: request.frame)
            jobs.append(CaptureJob(windowID: request.windowID, key: key, windowBox: windowBox))
        }

        guard !jobs.isEmpty else { return }

        await withTaskGroup(of: CapturedThumbnailFrame?.self) { group in
            var nextIndex = 0
            let initialBatch = min(max(1, maxConcurrency), jobs.count)

            for _ in 0..<initialBatch {
                let job = jobs[nextIndex]
                nextIndex += 1
                group.addTask {
                    await captureSingleWindow(
                        windowID: job.windowID,
                        key: job.key,
                        windowBox: job.windowBox,
                        maxWidth: clampedMaxWidth,
                        maxHeight: maxHeight
                    )
                }
            }

            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let captured = result {
                    await onCaptured(captured)
                }
                if nextIndex < jobs.count {
                    let job = jobs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await captureSingleWindow(
                            windowID: job.windowID,
                            key: job.key,
                            windowBox: job.windowBox,
                            maxWidth: clampedMaxWidth,
                            maxHeight: maxHeight
                        )
                    }
                }
            }
        }
    }

    private nonisolated static func captureSingleWindow(
        windowID: CGWindowID,
        key: ThumbnailCacheKey,
        windowBox: UncheckedSendableBox<SCWindow>,
        maxWidth: Int,
        maxHeight: Int
    ) async -> CapturedThumbnailFrame? {
        guard !Task.isCancelled else { return nil }
        let scWindow = windowBox.value
        let sourceWidth = Double(scWindow.frame.width)
        let sourceHeight = Double(scWindow.frame.height)
        guard sourceWidth.isFinite, sourceHeight.isFinite, sourceWidth > 1, sourceHeight > 1 else {
            return nil
        }

        let scale = min(Double(maxWidth) / sourceWidth, Double(maxHeight) / sourceHeight, 1.0)
        let pixelWidth = max(1, Int((sourceWidth * scale).rounded()))
        let pixelHeight = max(1, Int((sourceHeight * scale).rounded()))

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.showsCursor = false
        config.scalesToFit = true

        guard let cgImage = try? await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        ) else {
            return nil
        }

        return CapturedThumbnailFrame(
            windowID: windowID,
            key: key,
            cgImage: cgImage,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }

    // MARK: - Private Helpers

    private static func itemID(forWindowID windowID: CGWindowID) -> String {
        "wid:\(windowID)"
    }

    private static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn = axUIElementGetWindow else { return nil }
        var wid: CGWindowID = 0
        let status: Int32 = withExtendedLifetime(element) {
            let ptr = UnsafeRawPointer(Unmanaged.passUnretained(element).toOpaque())
            return fn(ptr, &wid)
        }
        guard status == AXError.success.rawValue, wid != 0 else {
            return nil
        }
        return wid
    }

    private func fetchCGWindowRecords() -> [CGWindowRecord] {
        guard let rawList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
        var records: [CGWindowRecord] = []
        records.reserveCapacity(rawList.count)

        for entry in rawList {
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == normalLayer else { continue }

            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let widNumber = entry[kCGWindowNumber as String] as? NSNumber,
                  let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber
            else {
                continue
            }

            let windowID = widNumber.uint32Value
            guard windowID != 0 else { continue }

            let bounds: CGRect
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let parsed = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) {
                bounds = parsed
            } else {
                bounds = .zero
            }

            let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let title = entry[kCGWindowName as String] as? String

            records.append(CGWindowRecord(
                windowID: windowID,
                pid: pidNumber.int32Value,
                title: title,
                bounds: bounds,
                isOnScreen: isOnScreen,
                zOrderIndex: records.count
            ))
        }

        return records
    }

    private func fallbackMatchCGWindow(
        axTitle: String,
        axFrame: CGRect?,
        candidates: [CGWindowRecord],
        alreadyMatched: Set<CGWindowID>
    ) -> CGWindowRecord? {
        let unmatched = candidates.filter { !alreadyMatched.contains($0.windowID) }
        guard !unmatched.isEmpty else { return nil }

        // First try matching by both frame and title.
        if let axFrame {
            if let exact = unmatched.first(where: { record in
                approxEqualRect(record.bounds, axFrame, tolerance: 4)
                    && (!axTitle.isEmpty && record.title == axTitle)
            }) {
                return exact
            }
            if let frameMatch = unmatched.first(where: { approxEqualRect($0.bounds, axFrame, tolerance: 4) }) {
                return frameMatch
            }
        }

        // Fall back to title match if available.
        if !axTitle.isEmpty, let titleMatch = unmatched.first(where: { $0.title == axTitle }) {
            return titleMatch
        }

        return nil
    }

    private func approxEqualRect(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }

    private func findAXWindow(for item: SwitcherWindowItem) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(item.pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeout)
        let windows = copyWindowArrayAttribute(kAXWindowsAttribute as CFString, from: appElement)
        guard !windows.isEmpty else { return nil }

        for window in windows {
            AXUIElementSetMessagingTimeout(window, Self.axMessagingTimeout)
        }

        if let targetWID = item.windowID {
            for window in windows {
                if Self.windowID(for: window) == targetWID {
                    return window
                }
            }
        }

        if !item.title.isEmpty {
            for window in windows {
                if let targetWID = item.windowID,
                   let candidateWID = Self.windowID(for: window),
                   candidateWID != targetWID {
                    continue
                }
                if copyStringAttribute(kAXTitleAttribute as CFString, from: window) == item.title {
                    return window
                }
            }
        }

        return nil
    }

    private func shouldIncludeAXWindow(_ window: AXUIElement) -> Bool {
        if let role = copyStringAttribute(kAXRoleAttribute as CFString, from: window),
           role != (kAXWindowRole as String) {
            return false
        }
        if let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, from: window) {
            let allowed: Set<String> = [
                kAXStandardWindowSubrole as String,
                kAXDialogSubrole as String
            ]
            if !allowed.contains(subrole) {
                return false
            }
        }
        return true
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = copyPointAttribute(kAXPositionAttribute as CFString, from: window),
              let size = copySizeAttribute(kAXSizeAttribute as CFString, from: window)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private func currentDisplayGeometries() -> [DisplayGeometry] {
        let primaryHeight: Double
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            primaryHeight = Double(primary.frame.height)
        } else {
            primaryHeight = Double(NSScreen.main?.frame.height ?? 0)
        }

        return NSScreen.screens.enumerated().map { index, screen in
            let id = Self.displayID(for: screen) ?? UInt32(index + 1)
            let quartzRect = WindowRect.fromCocoaRect(
                x: Double(screen.frame.origin.x),
                y: Double(screen.frame.origin.y),
                width: Double(screen.frame.size.width),
                height: Double(screen.frame.size.height),
                primaryScreenHeight: primaryHeight
            )
            return DisplayGeometry(displayID: id, quartzRect: quartzRect)
        }
    }

    private func displayID(forQuartzRect rect: CGRect, displays: [DisplayGeometry]) -> UInt32? {
        guard !displays.isEmpty else { return nil }
        let windowRect = WindowRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )

        var bestDisplayID: UInt32?
        var bestArea: Double = 0
        for display in displays {
            let area = windowRect.intersectionArea(with: display.quartzRect)
            if area > bestArea {
                bestArea = area
                bestDisplayID = display.displayID
            }
        }
        if let bestDisplayID {
            return bestDisplayID
        }

        let center = WindowPoint(x: windowRect.midX, y: windowRect.midY)
        return displays.first(where: { $0.quartzRect.contains(center) })?.displayID
            ?? displays.first?.displayID
    }

    private static func displayID(for screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // MARK: - AX Attribute Helpers

    private func copyWindowArrayAttribute(_ attribute: CFString, from element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let array = value as? [AXUIElement] else {
            return []
        }
        return array
    }

    private func copyElementAttribute(_ attribute: CFString, from element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        let resolved = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(resolved, Self.axMessagingTimeout)
        return resolved
    }

    private func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private func copyBoolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? Bool
    }

    private func copyPointAttribute(_ attribute: CFString, from element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private func copySizeAttribute(_ attribute: CFString, from element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let raw = value, CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }
}
