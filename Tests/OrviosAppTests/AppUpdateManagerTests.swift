import Foundation
import OrviosCore
import XCTest
@testable import OrviosApp

final class AppUpdateManagerParsingTests: XCTestCase {
    private let releasePath = "/Applications/orvios.app"

    private func parse(_ info: [String: Any]?, path: String? = nil) -> InstalledBuildInfo {
        AppUpdateManager.parseInstalledBuild(infoDictionary: info, bundlePath: path ?? releasePath)
    }

    // MARK: Release bundle

    func testReleaseBundleWithAllFields() {
        let build = parse([
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "99",
            "OrviosBuildCommit": "abcdef1234567890abcdef1234567890abcdef12",
            "OrviosBuildShortCommit": "abcdef1",
            "OrviosBuildNumber": 42,
            "OrviosBuildDate": "2026-12-01T10:00:00Z"
        ])

        XCTAssertEqual(build.shortVersion, "1.2.3")
        XCTAssertEqual(build.commit, "abcdef1234567890abcdef1234567890abcdef12")
        XCTAssertEqual(build.shortCommit, "abcdef1")
        XCTAssertEqual(build.buildNumber, 42, "OrviosBuildNumber wins over CFBundleVersion")
        XCTAssertEqual(build.buildDate, "2026-12-01T10:00:00Z")
        XCTAssertFalse(build.isLocalDevelopmentBuild)
        XCTAssertEqual(build.displayLabel, "1.2.3 · abcdef1 (#42)")
    }

    func testBuildNumberAcceptsIntegerValue() {
        let build = parse(["OrviosBuildNumber": 7])
        XCTAssertEqual(build.buildNumber, 7)
    }

    func testBuildNumberAcceptsNumericString() {
        let build = parse(["OrviosBuildNumber": "57"])
        XCTAssertEqual(build.buildNumber, 57)
    }

    func testBuildNumberFallsBackToBundleVersionWhenCommitIsPresent() {
        let build = parse([
            "OrviosBuildCommit": "abcdef1234567",
            "CFBundleVersion": "123"
        ])
        XCTAssertEqual(build.buildNumber, 123)
    }

    func testNonNumericBuildNumberStringFallsBackToBundleVersionWithCommit() {
        let build = parse([
            "OrviosBuildCommit": "abcdef1234567",
            "OrviosBuildNumber": "not-a-number",
            "CFBundleVersion": "8"
        ])
        XCTAssertEqual(build.buildNumber, 8)
    }

    func testBundleVersionIsIgnoredWithoutCommit() {
        let build = parse(["CFBundleVersion": "123"])
        XCTAssertNil(build.buildNumber)
        XCTAssertNil(build.commit)
    }

    func testNonNumericBundleVersionYieldsNoBuildNumber() {
        let build = parse([
            "OrviosBuildCommit": "abcdef1234567",
            "CFBundleVersion": "1.2.3"
        ])
        XCTAssertNil(build.buildNumber)
    }

    func testResolvedShortCommitDerivesFromFullCommit() {
        let build = parse([
            "CFBundleShortVersionString": "2.0.0",
            "OrviosBuildCommit": "1234567890abcdef"
        ])
        XCTAssertNil(build.shortCommit)
        XCTAssertEqual(build.resolvedShortCommit, "1234567")
        XCTAssertEqual(build.displayLabel, "2.0.0 · 1234567")
    }

    // MARK: Local development builds

    func testSwiftPMBuildDirectoryIsLocalDevelopmentBuild() {
        let build = parse(
            ["OrviosBuildCommit": "abcdef1234567"],
            path: "/Users/dev/orvios/.build/arm64-apple-macosx/debug/orvios.app"
        )
        XCTAssertTrue(build.isLocalDevelopmentBuild)
    }

    func testDerivedDataIsLocalDevelopmentBuild() {
        let build = parse(
            [:],
            path: "/Users/dev/Library/Developer/Xcode/DerivedData/orvios-abc/Build/Products/Debug/orvios.app"
        )
        XCTAssertTrue(build.isLocalDevelopmentBuild)
    }

    func testBundlePathWithoutAppSuffixIsLocalDevelopmentBuild() {
        XCTAssertTrue(parse([:], path: "/usr/local/bin/orvios").isLocalDevelopmentBuild)
        XCTAssertTrue(parse([:], path: "/Applications/Xcode.app/Contents/Developer/usr/bin").isLocalDevelopmentBuild)
    }

    func testInstalledAppBundlesAreNotLocalDevelopmentBuilds() {
        XCTAssertFalse(parse([:], path: "/Applications/orvios.app").isLocalDevelopmentBuild)
        XCTAssertFalse(parse([:], path: "/Users/someone/Applications/orvios.app").isLocalDevelopmentBuild)
    }

    func testLocalBuildWithoutCommitDisplaysLocalLabel() {
        let build = parse(
            ["CFBundleShortVersionString": "0.9.0"],
            path: "/Users/dev/orvios/.build/debug/orvios"
        )
        XCTAssertNil(build.commit)
        XCTAssertEqual(build.displayLabel, "0.9.0 (Local build)")
    }

    // MARK: Defaults for empty / missing data

    func testMissingInfoDictionaryDefaults() {
        let build = parse(nil)

        XCTAssertEqual(build.shortVersion, "0.1.0")
        XCTAssertNil(build.commit)
        XCTAssertNil(build.shortCommit)
        XCTAssertNil(build.buildNumber)
        XCTAssertNil(build.buildDate)
        XCTAssertFalse(build.isLocalDevelopmentBuild)
    }

    func testEmptyInfoDictionaryDefaults() {
        let build = parse([:])

        XCTAssertEqual(build.shortVersion, "0.1.0")
        XCTAssertNil(build.commit)
        XCTAssertNil(build.shortCommit)
        XCTAssertNil(build.buildNumber)
        XCTAssertNil(build.buildDate)
    }

    func testEmptyStringFieldsAreTreatedAsMissing() {
        let build = parse([
            "CFBundleShortVersionString": "",
            "OrviosBuildCommit": "",
            "OrviosBuildShortCommit": "",
            "OrviosBuildDate": "",
            "CFBundleVersion": "5"
        ])

        XCTAssertEqual(build.shortVersion, "0.1.0")
        XCTAssertNil(build.commit)
        XCTAssertNil(build.shortCommit)
        XCTAssertNil(build.buildDate)
        XCTAssertNil(build.buildNumber, "Empty commit must not enable the CFBundleVersion fallback")
        XCTAssertEqual(build.displayLabel, "0.1.0 (Local build)")
    }

    func testWrongValueTypesAreIgnored() {
        let build = parse([
            "CFBundleShortVersionString": 3,
            "OrviosBuildCommit": 12345,
            "OrviosBuildShortCommit": ["abc"],
            "OrviosBuildDate": Date(),
            "OrviosBuildNumber": 4.5
        ])

        XCTAssertEqual(build.shortVersion, "0.1.0")
        XCTAssertNil(build.commit)
        XCTAssertNil(build.shortCommit)
        XCTAssertNil(build.buildDate)
        XCTAssertNil(build.buildNumber)
    }

    // MARK: Constants

    func testStaticConstants() {
        XCTAssertEqual(AppUpdateManager.repository, "orvoss/orvios")
        XCTAssertEqual(AppUpdateManager.releaseTag, "latest")
        XCTAssertEqual(
            AppUpdateManager.manifestBaseURL,
            "https://github.com/orvoss/orvios/releases/download/latest/release.json"
        )
        XCTAssertEqual(
            AppUpdateManager.releasesPageURL,
            "https://github.com/orvoss/orvios/releases/tag/latest"
        )
        XCTAssertNotNil(URL(string: AppUpdateManager.manifestBaseURL))
        XCTAssertNotNil(URL(string: AppUpdateManager.releasesPageURL))
        XCTAssertEqual(AppUpdateManager.automaticCheckInterval, 6 * 60 * 60)
        XCTAssertEqual(AppUpdateManager.automaticCheckTolerance, 2 * 60 * 60)
        XCTAssertLessThan(AppUpdateManager.automaticCheckTolerance, AppUpdateManager.automaticCheckInterval)
        XCTAssertTrue(["arm64", "x86_64"].contains(AppUpdateManager.currentArchitecture))
    }

    func testStatusEquatable() {
        XCTAssertEqual(AppUpdateManager.Status.idle, .idle)
        XCTAssertEqual(AppUpdateManager.Status.downloading(progress: 0.5), .downloading(progress: 0.5))
        XCTAssertNotEqual(AppUpdateManager.Status.downloading(progress: 0.5), .downloading(progress: 0.6))
        XCTAssertEqual(AppUpdateManager.Status.failed("x"), .failed("x"))
        XCTAssertNotEqual(AppUpdateManager.Status.failed("x"), .failed("y"))
        XCTAssertNotEqual(AppUpdateManager.Status.idle, .checking)
    }
}

@MainActor
final class AppUpdateManagerStateTests: XCTestCase {
    func testInitialState() {
        let manager = AppUpdateManager()

        XCTAssertEqual(manager.status, .idle)
        XCTAssertNil(manager.latestRelease)
        XCTAssertNil(manager.lastChecked)
        XCTAssertFalse(manager.hasUpdate)
        XCTAssertFalse(manager.isBusy)
        XCTAssertFalse(manager.isChecking)
        XCTAssertFalse(manager.isDownloading)
        XCTAssertFalse(manager.isInstalling)
        XCTAssertEqual(manager.downloadProgress, 0)
        XCTAssertFalse(manager.isBannerVisible)
        XCTAssertFalse(manager.shouldShowMenuBarBanner)
        XCTAssertNil(manager.errorMessage)
        XCTAssertNil(manager.onStateChanged)
    }

    func testInstalledBuildLabelMatchesInstalledBuild() {
        let manager = AppUpdateManager()
        XCTAssertEqual(manager.installedBuildLabel, manager.installedBuild.displayLabel)
        XCTAssertEqual(
            manager.installedBuild,
            AppUpdateManager.parseInstalledBuild(
                infoDictionary: Bundle.main.infoDictionary,
                bundlePath: Bundle.main.bundlePath
            )
        )
    }

    func testDismissBannerOnIdleManagerIsHarmless() {
        let manager = AppUpdateManager()
        var stateChanges = 0
        manager.onStateChanged = { stateChanges += 1 }

        manager.dismissBanner()
        manager.dismissBanner()

        XCTAssertEqual(manager.status, .idle)
        XCTAssertFalse(manager.isBannerVisible)
        XCTAssertFalse(manager.shouldShowMenuBarBanner)
        XCTAssertEqual(stateChanges, 0)
    }

    func testCancelUpdateReturnsToIdleWithoutStateChangeCallback() {
        let manager = AppUpdateManager()
        var stateChanges = 0
        manager.onStateChanged = { stateChanges += 1 }

        manager.cancelUpdate()

        XCTAssertEqual(manager.status, .idle)
        XCTAssertFalse(manager.hasUpdate)
        XCTAssertFalse(manager.isBusy)
        XCTAssertNil(manager.errorMessage)
        XCTAssertEqual(stateChanges, 0, "Status did not change, so no callback should fire")
    }

    func testDownloadAndInstallWithoutManifestIsNoOp() {
        let manager = AppUpdateManager()

        manager.downloadAndInstallUpdate()

        XCTAssertEqual(manager.status, .idle)
        XCTAssertFalse(manager.isBannerVisible)
        XCTAssertFalse(manager.isBusy)
    }

    func testStopAndDisablingAutoChecksDoNotChangeState() {
        let manager = AppUpdateManager()

        manager.start(autoCheckEnabled: false)
        manager.setAutoCheckEnabled(false)
        manager.stopPeriodicChecks()
        manager.stop()

        XCTAssertEqual(manager.status, .idle)
        XCTAssertFalse(manager.shouldShowMenuBarBanner)
    }
}
