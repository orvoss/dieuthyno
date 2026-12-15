import XCTest
@testable import DieuthynoCore

final class AppUpdateTests: XCTestCase {
    private func sampleManifest(
        sha: String = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        shortSha: String = "bbbbbbb",
        buildNumber: Int? = 5,
        arch: String? = "universal"
    ) -> AppReleaseManifest {
        AppReleaseManifest(
            sha: sha,
            shortSha: shortSha,
            buildNumber: buildNumber,
            title: "Add menu bar self-updater",
            notes: "- bbbbbbb Add menu bar self-updater\n- aaaaaaa Initial scaffold",
            builtAt: "2026-12-06T12:30:00Z",
            arch: arch,
            downloadURL: "https://github.com/orvoss/dieuthyno/releases/download/latest/dieuthyno-\(shortSha).app.zip",
            sha256: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            sizeBytes: 2_500_000,
            releaseURL: "https://github.com/orvoss/dieuthyno/releases/tag/latest",
            runURL: "https://github.com/orvoss/dieuthyno/actions/runs/123"
        )
    }

    func testManifestDecodingAndNoteLines() throws {
        let json = """
        {
          "sha": "1234567890abcdef",
          "shortSha": "1234567",
          "buildNumber": 4,
          "title": "Fix force click",
          "notes": "- 1234567 Fix force click\\n\\n  - 0000000 Initial\\n",
          "builtAt": "2026-12-06T12:00:00Z",
          "arch": "universal",
          "downloadURL": "https://github.com/orvoss/dieuthyno/releases/download/latest/dieuthyno-1234567.app.zip",
          "sha256": "deadbeef",
          "sizeBytes": 1048576,
          "releaseURL": "https://github.com/orvoss/dieuthyno/releases/tag/latest",
          "runURL": "https://github.com/orvoss/dieuthyno/actions/runs/42"
        }
        """

        let decoded = try JSONDecoder().decode(AppReleaseManifest.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.shortSha, "1234567")
        XCTAssertEqual(decoded.buildNumber, 4)
        XCTAssertEqual(decoded.arch, "universal")
        XCTAssertEqual(decoded.releaseURL, "https://github.com/orvoss/dieuthyno/releases/tag/latest")
        XCTAssertEqual(decoded.noteLines, ["- 1234567 Fix force click", "- 0000000 Initial"])
        XCTAssertNotNil(decoded.formattedSize)
    }

    func testUpdateComparisonDetectsNewerCommit() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            shortCommit: "aaaaaaa",
            buildNumber: 4,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertTrue(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonMatchesSameCommitCaseInsensitive() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
            shortCommit: "BBBBBBB",
            buildNumber: 5,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonIgnoresOlderBuildNumber() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "cccccccccccccccccccccccccccccccccccccccc",
            shortCommit: "ccccccc",
            buildNumber: 10,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonSkipsLocalDevelopmentBuildWithoutCommit() {
        let localDev = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: nil,
            shortCommit: nil,
            buildNumber: nil,
            buildDate: nil,
            isLocalDevelopmentBuild: true
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: localDev, latest: sampleManifest()))

        let unstampedApp = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: nil,
            shortCommit: nil,
            buildNumber: nil,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertTrue(UpdateComparison.hasUpdate(installed: unstampedApp, latest: sampleManifest()))
    }

    func testDownloadPolicyValidatesGitHubRepoAndRejectsTraversalAndUntrustedHosts() {
        let valid = UpdateDownloadPolicy.validatedDownloadURL(
            "https://github.com/orvoss/dieuthyno/releases/download/latest/dieuthyno-bbbbbbb.app.zip",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNotNil(valid)

        let wrongRepo = UpdateDownloadPolicy.validatedDownloadURL(
            "https://github.com/someone-else/dieuthyno/releases/download/latest/dieuthyno.app.zip",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNil(wrongRepo)

        let pathTraversal = UpdateDownloadPolicy.validatedDownloadURL(
            "https://github.com/orvoss/dieuthyno/../../attacker/repo/releases/download/v1/evil.zip",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNil(pathTraversal)

        // Direct CDN URLs must not bypass the initial repository check; they are allowed on redirects only.
        let directCDN = UpdateDownloadPolicy.validatedDownloadURL(
            "https://objects.githubusercontent.com/github-production-release-asset/123",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNil(directCDN)

        let insecureHTTP = UpdateDownloadPolicy.validatedDownloadURL(
            "http://github.com/orvoss/dieuthyno/releases/download/latest/dieuthyno.app.zip",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNil(insecureHTTP)

        let evilHost = UpdateDownloadPolicy.validatedDownloadURL(
            "https://evil.example.com/orvoss/dieuthyno/dieuthyno.app.zip",
            repository: "orvoss/dieuthyno"
        )
        XCTAssertNil(evilHost)

        XCTAssertTrue(
            UpdateDownloadPolicy.isTrustedRedirectTarget(
                URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!
            )
        )
        XCTAssertFalse(
            UpdateDownloadPolicy.isTrustedRedirectTarget(
                URL(string: "https://evil.example.com/payload.zip")!
            )
        )
    }

    func testArchitectureCompatibility() {
        XCTAssertTrue(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: "universal", currentArch: "arm64"))
        XCTAssertTrue(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: "universal", currentArch: "x86_64"))
        XCTAssertTrue(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: nil, currentArch: "arm64"))
        XCTAssertTrue(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: "arm64", currentArch: "arm64"))
        XCTAssertFalse(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: "arm64", currentArch: "x86_64"))
        XCTAssertFalse(UpdateDownloadPolicy.isCompatibleArchitecture(manifestArch: "x86_64", currentArch: "arm64"))
    }

    func testInstallTargetValidation() {
        XCTAssertNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Applications/dieuthyno.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Volumes/dieuthyno/dieuthyno.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/private/var/folders/xx/AppTranslocation/1234/d/dieuthyno.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Applications/dieuthyno.app",
                isParentWritable: false
            )
        )
    }
}
