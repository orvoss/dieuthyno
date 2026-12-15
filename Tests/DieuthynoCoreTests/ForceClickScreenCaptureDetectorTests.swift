import XCTest
@testable import DieuthynoCore

final class ForceClickScreenCaptureDetectorTests: XCTestCase {
    private let display = ForceClickRect(x: 0, y: 0, width: 1512, height: 982)
    private let cursor = PointerPoint(x: 640, y: 420)

    func testKnownScreenshotAppsMatchBundleIDAndOwnerNames() {
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "com.apple.screencaptureui",
            ownerName: "Screenshot"
        ))
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "pl.maketheweb.cleanshotx",
            ownerName: "CleanShot X"
        ))
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "pl.maketheweb.cleanshotx-setapp",
            ownerName: "CleanShot X"
        ))
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "cc.ffitch.shottr",
            ownerName: "Shottr"
        ))
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: nil,
            ownerName: "screencapture"
        ))
        XCTAssertTrue(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "com.indie.SuperScreenshot",
            ownerName: "SuperScreenshot"
        ))
        XCTAssertFalse(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "com.apple.Safari",
            ownerName: "Safari"
        ))
        XCTAssertFalse(ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: "com.google.Chrome",
            ownerName: "Google Chrome"
        ))
    }

    func testDetectsTransparentAppleScreencaptureShieldAndBundlelessHelper() {
        let appleShield = ForceClickWindowSnapshot(
            ownerPID: 500,
            ownerName: "screencaptureui",
            bundleIdentifier: "com.apple.screencaptureui",
            layer: 1000,
            alpha: 0.0,
            bounds: display
        )
        let safari = ForceClickWindowSnapshot(
            ownerPID: 100,
            ownerName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            layer: 0,
            alpha: 1.0,
            bounds: display
        )

        XCTAssertTrue(
            ForceClickScreenCaptureDetector.isScreenCaptureActive(
                at: cursor,
                windows: [appleShield, safari],
                displayBounds: [display],
                frontmostBundleIdentifier: "com.apple.Safari",
                isOwnRegionSelectionActive: false
            )
        )

        let cliHelper = ForceClickWindowSnapshot(
            ownerPID: 501,
            ownerName: "screencapture",
            bundleIdentifier: nil,
            layer: 1000,
            alpha: 1.0,
            bounds: display
        )
        XCTAssertTrue(
            ForceClickScreenCaptureDetector.isScreenCaptureActive(
                at: cursor,
                windows: [cliHelper, safari],
                displayBounds: [display],
                frontmostBundleIdentifier: "com.apple.Safari",
                isOwnRegionSelectionActive: false
            )
        )
    }

    func testDetectsUnlistedThirdPartyFullscreenCaptureOverlayAndOwnRegionOverlay() {
        let customOverlay = ForceClickWindowSnapshot(
            ownerPID: 777,
            ownerName: "CustomSnip",
            bundleIdentifier: "io.example.customsnip",
            layer: 1000,
            alpha: 1.0,
            bounds: display
        )
        let chrome = ForceClickWindowSnapshot(
            ownerPID: 101,
            ownerName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            layer: 0,
            alpha: 1.0,
            bounds: display
        )

        XCTAssertTrue(
            ForceClickScreenCaptureDetector.isScreenCaptureActive(
                at: cursor,
                windows: [customOverlay, chrome],
                displayBounds: [display],
                frontmostBundleIdentifier: "com.google.Chrome",
                isOwnRegionSelectionActive: false
            )
        )

        XCTAssertTrue(
            ForceClickScreenCaptureDetector.isScreenCaptureActive(
                at: cursor,
                windows: [chrome],
                displayBounds: [display],
                frontmostBundleIdentifier: "com.google.Chrome",
                isOwnRegionSelectionActive: true
            )
        )
    }

    func testDoesNotFalselyTriggerForNormalFullscreenAppsMenuBarFloatingPanelsOrDimmers() {
        let menuBar = ForceClickWindowSnapshot(
            ownerPID: 10,
            ownerName: "Window Server",
            bundleIdentifier: nil,
            layer: 25,
            alpha: 1.0,
            bounds: ForceClickRect(x: 0, y: 0, width: 1512, height: 38)
        )
        let dimmer = ForceClickWindowSnapshot(
            ownerPID: 20,
            ownerName: "HazeOver",
            bundleIdentifier: "com.pointum.hazeover",
            layer: 25,
            alpha: 0.4,
            bounds: display
        )
        let floatingShelf = ForceClickWindowSnapshot(
            ownerPID: 30,
            ownerName: "QuickNote",
            bundleIdentifier: "com.example.quicknote",
            layer: 25,
            alpha: 1.0,
            bounds: ForceClickRect(x: 500, y: 300, width: 220, height: 220)
        )
        let safariFullscreen = ForceClickWindowSnapshot(
            ownerPID: 100,
            ownerName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            layer: 0,
            alpha: 1.0,
            bounds: display
        )
        // Background screenshot editor buried underneath Safari must not block Force Click in Safari.
        let buriedCleanShotEditor = ForceClickWindowSnapshot(
            ownerPID: 200,
            ownerName: "CleanShot X",
            bundleIdentifier: "pl.maketheweb.cleanshotx",
            layer: 0,
            alpha: 1.0,
            bounds: display
        )

        XCTAssertFalse(
            ForceClickScreenCaptureDetector.isScreenCaptureActive(
                at: cursor,
                windows: [menuBar, dimmer, floatingShelf, safariFullscreen, buriedCleanShotEditor],
                displayBounds: [display],
                frontmostBundleIdentifier: "com.apple.Safari",
                isOwnRegionSelectionActive: false
            )
        )
    }

    func testTopmostBundleIdentifierSkipsOwnProcessAndInvisibleWindows() {
        let ownPanel = ForceClickWindowSnapshot(
            ownerPID: 1,
            ownerName: "dieuthyno",
            bundleIdentifier: "com.dieuthyno.app",
            layer: 3,
            alpha: 1.0,
            bounds: display,
            isOwnProcess: true
        )
        let hiddenWindow = ForceClickWindowSnapshot(
            ownerPID: 2,
            ownerName: "Hidden",
            bundleIdentifier: "com.example.hidden",
            layer: 0,
            alpha: 0.0,
            bounds: display
        )
        let safari = ForceClickWindowSnapshot(
            ownerPID: 3,
            ownerName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            layer: 0,
            alpha: 1.0,
            bounds: display
        )

        XCTAssertEqual(
            ForceClickScreenCaptureDetector.topmostBundleIdentifier(
                at: cursor,
                windows: [ownPanel, hiddenWindow, safari]
            ),
            "com.apple.Safari"
        )
    }
}
