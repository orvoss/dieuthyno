import Foundation

/// Platform-independent rectangle in Quartz global display coordinates (top-left origin).
public struct ForceClickRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool {
        width <= 0 || height <= 0
    }

    public func contains(_ point: PointerPoint) -> Bool {
        guard !isEmpty else { return false }
        return point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
    }

    /// Returns `true` when this rectangle covers at least `minimumFraction` of `display`'s width and height.
    public func coversMost(of display: ForceClickRect, minimumFraction: Double = 0.85) -> Bool {
        guard !isEmpty, !display.isEmpty else { return false }
        let overlapMinX = max(x, display.x)
        let overlapMaxX = min(x + width, display.x + display.width)
        let overlapMinY = max(y, display.y)
        let overlapMaxY = min(y + height, display.y + display.height)
        let overlapWidth = max(0, overlapMaxX - overlapMinX)
        let overlapHeight = max(0, overlapMaxY - overlapMinY)
        return overlapWidth >= display.width * minimumFraction
            && overlapHeight >= display.height * minimumFraction
    }
}

/// Platform-independent snapshot of a Quartz on-screen window entry from `CGWindowListCopyWindowInfo`.
public struct ForceClickWindowSnapshot: Equatable, Sendable {
    public let ownerPID: Int32
    public let ownerName: String?
    public let bundleIdentifier: String?
    public let layer: Int
    public let alpha: Double
    public let bounds: ForceClickRect
    public let isOwnProcess: Bool

    public init(
        ownerPID: Int32,
        ownerName: String?,
        bundleIdentifier: String?,
        layer: Int,
        alpha: Double,
        bounds: ForceClickRect,
        isOwnProcess: Bool = false
    ) {
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.isOwnProcess = isOwnProcess
    }
}

/// Pure, deterministic detector that identifies active macOS screenshot / screen-capture sessions
/// so Force Click never interferes with area selection or window capture.
public enum ForceClickScreenCaptureDetector {
    /// Window layers at or above `kCGStatusWindowLevel` (`25`, above `kCGMainMenuWindowLevel` = 24)
    /// are used by screenshot & OCR capture overlays to intercept clicks across the entire screen.
    public static let elevatedCaptureOverlayMinLayer: Int = 25

    /// Known macOS screenshot and screen-capture bundle identifiers (exact or prefix match, lowercased).
    public static let knownScreenshotBundlePrefixes: [String] = [
        "com.apple.screencaptureui",
        "com.apple.screenshot.launcher",
        "pl.maketheweb.cleanshotx",
        "com.cleanshot.",
        "app.cleanshot.",
        "cc.ffitch.shottr",
        "com.shottr.",
        "com.xnapper.",
        "com.techsmith.snagit",
        "com.skitch.skitch",
        "com.monosnap.monosnap",
        "com.skillbrains.lightshot",
        "org.flameshot.flameshot",
        "com.getgreenshot.greenshot",
        "com.globaldelight.capto",
        "net.mkswap.dropshare",
        "com.linebreak.cloudappmacosx",
        "com.liule.snipaste",
        "com.pixpin.",
        "cn.better365.ishot",
        "com.xniplab.xnip",
        "at.eternalstorms.screenfloat",
        "com.bettershot.",
        "com.macshot."
    ]

    /// Known screenshot helper / process owner names (lowercased, substring or exact match).
    private static let knownScreenshotOwnerKeywords: [String] = [
        "screencapture",
        "screenshot",
        "cleanshot",
        "shottr",
        "xnapper",
        "snagit",
        "snipaste",
        "pixpin",
        "flameshot",
        "greenshot",
        "monosnap",
        "lightshot",
        "skitch",
        "ishot",
        "xnip",
        "screenfloat",
        "capto"
    ]

    /// System chrome and passive screen-dimmer apps that should NOT be mistaken for screenshot overlays
    /// by the generic elevated-fullscreen heuristic.
    private static let nonCaptureOverlayBundlePrefixes: [String] = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.windowmanager",
        "com.apple.wallpaper",
        "com.apple.universalcontrol",
        "com.pointum.hazeover",
        "com.fyi.lunar",
        "app.monitorcontrol.monitorcontrol",
        "org.herf.flux",
        "pro.betterdisplay.betterdisplay",
        "com.getvivid.vivid"
    ]

    private static let nonCaptureOverlayOwnerNames: Set<String> = [
        "window server",
        "dock",
        "control center",
        "notification center",
        "wallpaper",
        "hazeover",
        "lunar",
        "monitorcontrol",
        "flux",
        "f.lux",
        "betterdisplay",
        "vivid"
    ]

    /// Returns `true` if `bundleIdentifier` or `ownerName` belongs to a known screenshot / capture app.
    public static func isKnownScreenshotApp(
        bundleIdentifier: String?,
        ownerName: String?
    ) -> Bool {
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundle.isEmpty
        {
            if bundle.contains("screencapture") || bundle.contains("screenshot") {
                return true
            }
            for prefix in knownScreenshotBundlePrefixes {
                if bundle == prefix || bundle.hasPrefix(prefix) {
                    return true
                }
            }
        }

        if let owner = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !owner.isEmpty
        {
            for keyword in knownScreenshotOwnerKeywords {
                if owner.contains(keyword) {
                    return true
                }
            }
        }

        return false
    }

    /// Evaluates whether a screenshot or screen-capture overlay is actively intercepting clicks at `point`.
    ///
    /// `windows` must be ordered front-to-back (matching `CGWindowListCopyWindowInfo` output).
    public static func isScreenCaptureActive(
        at point: PointerPoint,
        windows: [ForceClickWindowSnapshot],
        displayBounds: [ForceClickRect],
        frontmostBundleIdentifier: String?,
        isOwnRegionSelectionActive: Bool
    ) -> Bool {
        if isOwnRegionSelectionActive {
            return true
        }

        if isKnownScreenshotApp(bundleIdentifier: frontmostBundleIdentifier, ownerName: nil) {
            return true
        }

        let activeDisplay = displayBounds.first { $0.contains(point) }

        for window in windows {
            // Skip desktop/wallpaper layers below normal windows.
            if window.layer < 0 {
                continue
            }
            guard window.bounds.contains(point) else {
                continue
            }

            // 1. Known screenshot app/process window under the cursor (including transparent
            //    elevated capture shields like `screencaptureui` and bundleless `screencapture`).
            if isKnownScreenshotApp(bundleIdentifier: window.bundleIdentifier, ownerName: window.ownerName) {
                if window.alpha > 0 || window.layer >= 20 {
                    return true
                }
            }

            // 2. Generic full-screen capture overlay above the menu bar (`layer >= 25`) from any
            //    screenshot, OCR, or screen-recording tool (including unlisted apps and dieuthyno OCR).
            if window.layer >= elevatedCaptureOverlayMinLayer,
               window.alpha > 0,
               !isNonCaptureSystemOrDimmer(bundleIdentifier: window.bundleIdentifier, ownerName: window.ownerName),
               let activeDisplay,
               window.bounds.coversMost(of: activeDisplay)
            {
                return true
            }

            // Stop scanning once we reach the first visible normal application window underneath
            // so a background screenshot editor window buried behind Safari does not suppress Force Click.
            if window.layer == 0, window.alpha > 0, !window.isOwnProcess {
                break
            }
        }

        return false
    }

    /// Resolves the topmost visible third-party app bundle identifier under `point` from a window snapshot list.
    public static func topmostBundleIdentifier(
        at point: PointerPoint,
        windows: [ForceClickWindowSnapshot]
    ) -> String? {
        for window in windows {
            if window.isOwnProcess { continue }
            if window.alpha <= 0 { continue }
            if window.layer < 0 { continue }
            guard window.bounds.contains(point) else { continue }
            if let bundleID = window.bundleIdentifier, !bundleID.isEmpty {
                return bundleID
            }
        }
        return nil
    }

    private static func isNonCaptureSystemOrDimmer(
        bundleIdentifier: String?,
        ownerName: String?
    ) -> Bool {
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundle.isEmpty
        {
            for prefix in nonCaptureOverlayBundlePrefixes {
                if bundle == prefix || bundle.hasPrefix(prefix) {
                    return true
                }
            }
        }
        if let owner = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           nonCaptureOverlayOwnerNames.contains(owner)
        {
            return true
        }
        return false
    }
}
