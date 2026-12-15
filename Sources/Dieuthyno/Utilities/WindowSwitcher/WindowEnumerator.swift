import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import DieuthynoCore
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

    private typealias CGSMainConnectionIDFunc = @convention(c) () -> Int32
    private typealias CGSCopyManagedDisplaySpacesFunc = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CGSCopySpacesForWindowsFunc = @convention(c) (Int32, UInt32, CFArray) -> Unmanaged<CFArray>?

    private struct SpaceBridge {
        let mainConnectionID: CGSMainConnectionIDFunc
        let copyManagedDisplaySpaces: CGSCopyManagedDisplaySpacesFunc
        let copySpacesForWindows: CGSCopySpacesForWindowsFunc
    }

    private static let spaceBridge: SpaceBridge? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        let skyLightHandle = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_LAZY
        )

        func resolveSymbol(_ names: [String]) -> UnsafeMutableRawPointer? {
            for name in names {
                if let sym = dlsym(rtldDefault, name) {
                    return sym
                }
                if let skyLightHandle, let sym = dlsym(skyLightHandle, name) {
                    return sym
                }
            }
            return nil
        }

        guard let connSym = resolveSymbol(["CGSMainConnectionID", "SLSMainConnectionID"]),
              let displaySpacesSym = resolveSymbol(["CGSCopyManagedDisplaySpaces", "SLSCopyManagedDisplaySpaces"]),
              let windowSpacesSym = resolveSymbol(["CGSCopySpacesForWindows", "SLSCopySpacesForWindows"])
        else {
            return nil
        }

        return SpaceBridge(
            mainConnectionID: unsafeBitCast(connSym, to: CGSMainConnectionIDFunc.self),
            copyManagedDisplaySpaces: unsafeBitCast(displaySpacesSym, to: CGSCopyManagedDisplaySpacesFunc.self),
            copySpacesForWindows: unsafeBitCast(windowSpacesSym, to: CGSCopySpacesForWindowsFunc.self)
        )
    }()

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
        let rawCGWindows = fetchCGWindowRecords()
        let spaceTopology = Self.fetchSpaceTopology()
        let displays = currentDisplayGeometries()
        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }

        var appSnapshots: [RunningAppSnapshot] = []
        appSnapshots.reserveCapacity(regularApps.count)
        var axWindowsByPID: [pid_t: [AXUIElement]] = [:]
        var seenPIDs: Set<pid_t> = []

        for app in regularApps {
            let pid = app.processIdentifier
            guard seenPIDs.insert(pid).inserted else { continue }

            let bundleID = app.bundleIdentifier
            let appName = app.localizedName ?? bundleID ?? "App"
            let isHidden = app.isHidden

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeout)
            let axQuery = copyWindowArrayAttribute(kAXWindowsAttribute as CFString, from: appElement)
            axWindowsByPID[pid] = axQuery.windows

            var axCandidates: [RawAXWindowInfo] = []
            axCandidates.reserveCapacity(axQuery.windows.count)

            for (axIndex, axWindow) in axQuery.windows.enumerated() {
                AXUIElementSetMessagingTimeout(axWindow, Self.axMessagingTimeout)
                let directWID = Self.windowID(for: axWindow)
                let role = copyStringAttribute(kAXRoleAttribute as CFString, from: axWindow)
                let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, from: axWindow)

                // Record ineligible AX elements with their directWID so the reconciler marks
                // them handled without performing extra AX IPC calls for title/frame.
                guard WindowEnumerationReconciler.isEligibleAXWindow(role: role, subrole: subrole) else {
                    axCandidates.append(
                        RawAXWindowInfo(
                            axIndex: axIndex,
                            directWindowID: directWID,
                            role: role,
                            subrole: subrole
                        )
                    )
                    continue
                }

                let isMinimized = copyBoolAttribute(kAXMinimizedAttribute as CFString, from: axWindow) ?? false
                let axFrame = frame(of: axWindow).map {
                    WindowRect(
                        x: Double($0.origin.x),
                        y: Double($0.origin.y),
                        width: Double($0.size.width),
                        height: Double($0.size.height)
                    )
                }

                if !isMinimized, let axFrame,
                   (axFrame.width < WindowEnumerationReconciler.minimumWindowDimension
                    || axFrame.height < WindowEnumerationReconciler.minimumWindowDimension) {
                    axCandidates.append(
                        RawAXWindowInfo(
                            axIndex: axIndex,
                            directWindowID: directWID,
                            role: role,
                            subrole: subrole,
                            frame: axFrame,
                            isMinimized: false
                        )
                    )
                    continue
                }

                let axTitle = copyStringAttribute(kAXTitleAttribute as CFString, from: axWindow) ?? ""
                axCandidates.append(
                    RawAXWindowInfo(
                        axIndex: axIndex,
                        directWindowID: directWID,
                        role: role,
                        subrole: subrole,
                        title: axTitle,
                        frame: axFrame,
                        isMinimized: isMinimized
                    )
                )
            }

            appSnapshots.append(
                RunningAppSnapshot(
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    isHidden: isHidden,
                    axQuerySucceeded: axQuery.succeeded,
                    axWindows: axCandidates
                )
            )
        }

        var spaceCache: [UInt32: Set<UInt64>] = [:]
        var unavailableSpaceLookups: Set<UInt32> = []

        let reconciled = WindowEnumerationReconciler.reconcile(
            apps: appSnapshots,
            cgWindows: rawCGWindows,
            normalWindowLayer: normalLayer,
            spaceTopology: spaceTopology,
            spacesForWindow: { windowID in
                if let cached = spaceCache[windowID] {
                    return cached
                }
                if unavailableSpaceLookups.contains(windowID) {
                    return nil
                }
                if let resolved = Self.spaces(forWindowID: windowID) {
                    spaceCache[windowID] = resolved
                    return resolved
                }
                unavailableSpaceLookups.insert(windowID)
                return nil
            },
            displayIDForRect: { rect in
                self.displayID(forWindowRect: rect, displays: displays)
            }
        )

        return reconciled.map { entry in
            let axWindow: AXUIElement?
            if let axIndex = entry.axIndex,
               let appAX = axWindowsByPID[entry.item.pid],
               appAX.indices.contains(axIndex) {
                axWindow = appAX[axIndex]
            } else {
                axWindow = nil
            }
            let cgFrame = entry.frame.map {
                CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            }
            return EnumeratedWindow(item: entry.item, axWindow: axWindow, frame: cgFrame)
        }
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
        WindowEnumerationReconciler.itemID(forWindowID: windowID)
    }

    private static func fetchSpaceTopology() -> WindowSpaceTopology? {
        guard let bridge = spaceBridge else { return nil }
        let cid = bridge.mainConnectionID()
        guard let managedSpaces = bridge.copyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }

        var activeSpaceIDs: Set<UInt64> = []
        var inactiveUserSpaceIDs: Set<UInt64> = []
        var inactiveFullscreenSpaceIDs: Set<UInt64> = []

        for display in managedSpaces {
            if let currentSpace = display["Current Space"] as? [String: Any],
               let spaceID = (currentSpace["ManagedSpaceID"] as? NSNumber)?.uint64Value {
                activeSpaceIDs.insert(spaceID)
            }
        }

        for display in managedSpaces {
            guard let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            for space in spaces {
                guard let spaceID = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                guard !activeSpaceIDs.contains(spaceID) else { continue }
                let spaceType = (space["type"] as? NSNumber)?.intValue ?? 0
                if spaceType == 0 {
                    inactiveUserSpaceIDs.insert(spaceID)
                } else if spaceType == 4 {
                    inactiveFullscreenSpaceIDs.insert(spaceID)
                }
            }
        }

        guard !activeSpaceIDs.isEmpty || !inactiveUserSpaceIDs.isEmpty || !inactiveFullscreenSpaceIDs.isEmpty else {
            return nil
        }

        return WindowSpaceTopology(
            activeSpaceIDs: activeSpaceIDs,
            inactiveUserSpaceIDs: inactiveUserSpaceIDs,
            inactiveFullscreenSpaceIDs: inactiveFullscreenSpaceIDs
        )
    }

    private static func spaces(forWindowID windowID: CGWindowID) -> Set<UInt64>? {
        guard let bridge = spaceBridge else { return nil }
        let cid = bridge.mainConnectionID()
        let windowIDs: CFArray = [NSNumber(value: windowID)] as CFArray
        // 0x7 = kCGSAllSpacesMask (current + other + user spaces).
        guard let rawSpaces = bridge.copySpacesForWindows(cid, 0x7, windowIDs)?.takeRetainedValue() else {
            return nil
        }
        guard let numbers = rawSpaces as? [NSNumber] else {
            return []
        }
        return Set(numbers.map(\.uint64Value))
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

    private func fetchCGWindowRecords() -> [RawCGWindowInfo] {
        guard let rawList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var records: [RawCGWindowInfo] = []
        records.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let widNumber = entry[kCGWindowNumber as String] as? NSNumber,
                  let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber
            else {
                continue
            }

            let windowID = widNumber.uint32Value
            guard windowID != 0 else { continue }

            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0

            let bounds: WindowRect
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let parsed = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) {
                bounds = WindowRect(
                    x: Double(parsed.origin.x),
                    y: Double(parsed.origin.y),
                    width: Double(parsed.size.width),
                    height: Double(parsed.size.height)
                )
            } else {
                bounds = WindowRect(x: 0, y: 0, width: 0, height: 0)
            }

            let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let title = entry[kCGWindowName as String] as? String

            records.append(RawCGWindowInfo(
                windowID: windowID,
                pid: pidNumber.int32Value,
                title: title,
                bounds: bounds,
                layer: layer,
                alpha: alpha,
                isOnScreen: isOnScreen,
                zOrderIndex: records.count
            ))
        }

        return records
    }

    private func findAXWindow(for item: SwitcherWindowItem) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(item.pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeout)
        let windows = copyWindowArrayAttribute(kAXWindowsAttribute as CFString, from: appElement).windows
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

    private func displayID(forWindowRect windowRect: WindowRect, displays: [DisplayGeometry]) -> UInt32? {
        guard !displays.isEmpty else { return nil }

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

    private func copyWindowArrayAttribute(
        _ attribute: CFString,
        from element: AXUIElement
    ) -> (windows: [AXUIElement], succeeded: Bool) {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        if status == .noValue {
            return ([], true)
        }
        guard status == .success, let array = value as? [AXUIElement] else {
            return ([], false)
        }
        return (array, true)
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
