import Foundation
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

final class AppUpdateManagerParsingTests: XCTestCase {
    private let releasePath = "/Applications/dieuthyno.app"

    private func parse(_ info: [String: Any]?, path: String? = nil) -> InstalledBuildInfo {
        AppUpdateManager.parseInstalledBuild(infoDictionary: info, bundlePath: path ?? releasePath)
    }

    // MARK: Release bundle

    func testReleaseBundleWithAllFields() {
        let build = parse([
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "99",
            "DieuthynoBuildCommit": "abcdef1234567890abcdef1234567890abcdef12",
            "DieuthynoBuildShortCommit": "abcdef1",
            "DieuthynoBuildNumber": 42,
            "DieuthynoBuildDate": "2026-12-01T10:00:00Z"
        ])

        XCTAssertEqual(build.shortVersion, "1.2.3")
        XCTAssertEqual(build.commit, "abcdef1234567890abcdef1234567890abcdef12")
        XCTAssertEqual(build.shortCommit, "abcdef1")
        XCTAssertEqual(build.buildNumber, 42, "DieuthynoBuildNumber wins over CFBundleVersion")
        XCTAssertEqual(build.buildDate, "2026-12-01T10:00:00Z")
        XCTAssertFalse(build.isLocalDevelopmentBuild)
        XCTAssertEqual(build.displayLabel, "1.2.3 · abcdef1 (#42)")
    }

    func testBuildNumberAcceptsIntegerValue() {
        let build = parse(["DieuthynoBuildNumber": 7])
        XCTAssertEqual(build.buildNumber, 7)
    }

    func testBuildNumberAcceptsNumericString() {
        let build = parse(["DieuthynoBuildNumber": "57"])
        XCTAssertEqual(build.buildNumber, 57)
    }

    func testBuildNumberFallsBackToBundleVersionWhenCommitIsPresent() {
        let build = parse([
            "DieuthynoBuildCommit": "abcdef1234567",
            "CFBundleVersion": "123"
        ])
        XCTAssertEqual(build.buildNumber, 123)
    }

    func testNonNumericBuildNumberStringFallsBackToBundleVersionWithCommit() {
        let build = parse([
            "DieuthynoBuildCommit": "abcdef1234567",
            "DieuthynoBuildNumber": "not-a-number",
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
            "DieuthynoBuildCommit": "abcdef1234567",
            "CFBundleVersion": "1.2.3"
        ])
        XCTAssertNil(build.buildNumber)
    }

    func testResolvedShortCommitDerivesFromFullCommit() {
        let build = parse([
            "CFBundleShortVersionString": "2.0.0",
            "DieuthynoBuildCommit": "1234567890abcdef"
        ])
        XCTAssertNil(build.shortCommit)
        XCTAssertEqual(build.resolvedShortCommit, "1234567")
        XCTAssertEqual(build.displayLabel, "2.0.0 · 1234567")
    }

    // MARK: Local development builds

    func testSwiftPMBuildDirectoryIsLocalDevelopmentBuild() {
        let build = parse(
            ["DieuthynoBuildCommit": "abcdef1234567"],
            path: "/Users/dev/dieuthyno/.build/arm64-apple-macosx/debug/dieuthyno.app"
        )
        XCTAssertTrue(build.isLocalDevelopmentBuild)
    }

    func testDerivedDataIsLocalDevelopmentBuild() {
        let build = parse(
            [:],
            path: "/Users/dev/Library/Developer/Xcode/DerivedData/dieuthyno-abc/Build/Products/Debug/dieuthyno.app"
        )
        XCTAssertTrue(build.isLocalDevelopmentBuild)
    }

    func testBundlePathWithoutAppSuffixIsLocalDevelopmentBuild() {
        XCTAssertTrue(parse([:], path: "/usr/local/bin/dieuthyno").isLocalDevelopmentBuild)
        XCTAssertTrue(parse([:], path: "/Applications/Xcode.app/Contents/Developer/usr/bin").isLocalDevelopmentBuild)
    }

    func testInstalledAppBundlesAreNotLocalDevelopmentBuilds() {
        XCTAssertFalse(parse([:], path: "/Applications/dieuthyno.app").isLocalDevelopmentBuild)
        XCTAssertFalse(parse([:], path: "/Users/someone/Applications/dieuthyno.app").isLocalDevelopmentBuild)
    }

    func testLocalBuildWithoutCommitDisplaysLocalLabel() {
        let build = parse(
            ["CFBundleShortVersionString": "0.9.0"],
            path: "/Users/dev/dieuthyno/.build/debug/dieuthyno"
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
            "DieuthynoBuildCommit": "",
            "DieuthynoBuildShortCommit": "",
            "DieuthynoBuildDate": "",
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
            "DieuthynoBuildCommit": 12345,
            "DieuthynoBuildShortCommit": ["abc"],
            "DieuthynoBuildDate": Date(),
            "DieuthynoBuildNumber": 4.5
        ])

        XCTAssertEqual(build.shortVersion, "0.1.0")
        XCTAssertNil(build.commit)
        XCTAssertNil(build.shortCommit)
        XCTAssertNil(build.buildDate)
        XCTAssertNil(build.buildNumber)
    }

    // MARK: Constants

    func testStaticConstants() {
        XCTAssertEqual(AppUpdateManager.repository, "orvoss/dieuthyno")
        XCTAssertEqual(AppUpdateManager.releaseTag, "latest")
        XCTAssertEqual(
            AppUpdateManager.manifestBaseURL,
            "https://github.com/orvoss/dieuthyno/releases/download/latest/release.json"
        )
        XCTAssertEqual(
            AppUpdateManager.releasesPageURL,
            "https://github.com/orvoss/dieuthyno/releases/tag/latest"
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

final class AppUpdateManagerCodeSigningTests: XCTestCase {
    func testTeamIDMatchSucceeds() throws {
        let running = CodeSigningIdentity(teamID: "TEAM123456", leafCertificateSHA256: "aaaa")
        let candidate = CodeSigningIdentity(teamID: "TEAM123456", leafCertificateSHA256: "bbbb")
        XCTAssertNoThrow(try AppUpdateManager.validateSigningIdentity(running: running, candidate: candidate))
    }

    func testTeamIDMismatchThrows() {
        let running = CodeSigningIdentity(teamID: "TEAM123456", leafCertificateSHA256: "aaaa")
        let candidate = CodeSigningIdentity(teamID: "OTHER99999", leafCertificateSHA256: "aaaa")
        XCTAssertThrowsError(try AppUpdateManager.validateSigningIdentity(running: running, candidate: candidate)) { error in
            XCTAssertTrue(error.localizedDescription.contains("different team"))
        }
    }

    func testSelfSignedLeafHashMatchSucceeds() throws {
        let running = CodeSigningIdentity(teamID: nil, leafCertificateSHA256: "deadbeef")
        let candidate = CodeSigningIdentity(teamID: nil, leafCertificateSHA256: "deadbeef")
        XCTAssertNoThrow(try AppUpdateManager.validateSigningIdentity(running: running, candidate: candidate))
    }

    func testEmptyTeamIDFallsBackToLeafHashCheck() {
        let running = CodeSigningIdentity(teamID: "", leafCertificateSHA256: "deadbeef")
        let candidate = CodeSigningIdentity(teamID: "", leafCertificateSHA256: "cafebabe")
        XCTAssertThrowsError(try AppUpdateManager.validateSigningIdentity(running: running, candidate: candidate)) { error in
            XCTAssertTrue(error.localizedDescription.contains("different certificate"))
        }
    }

    func testAdHocRunningIdentityAcceptsAnyValidCandidate() throws {
        let running = CodeSigningIdentity(teamID: nil, leafCertificateSHA256: nil)
        let candidate = CodeSigningIdentity(teamID: nil, leafCertificateSHA256: "deadbeef")
        XCTAssertNoThrow(try AppUpdateManager.validateSigningIdentity(running: running, candidate: candidate))
    }

    func testSecurityErrorSummaryIncludesStatusCode() {
        let summary = AppUpdateManager.securityErrorSummary(-67062)
        XCTAssertTrue(summary.contains("-67062"))
    }
}
