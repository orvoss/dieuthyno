import Foundation
import XCTest
@testable import DieuthynoNotch

final class UpstreamUpdateManagerTests: XCTestCase {
    func testCompareEndpointsTargetUpstreamRepoWithPinnedCommitSHA() {
        let endpoint = UpstreamUpdateManager.makeCompareEndpoint()
        let compareURL = UpstreamUpdateManager.makeCompareURL()
        let sha = UpstreamUpdateManager.lastSyncedCommitSHA

        XCTAssertEqual(sha.count, 40)
        XCTAssertEqual(
            endpoint,
            "https://api.github.com/repos/TheBoredTeam/boring.notch/compare/\(sha)...main"
        )
        XCTAssertEqual(
            compareURL.absoluteString,
            "https://github.com/TheBoredTeam/boring.notch/compare/\(sha)...main"
        )
        XCTAssertFalse(endpoint.contains("orvoss/boring.notch"))
        XCTAssertFalse(compareURL.absoluteString.contains("orvoss/boring.notch"))
    }

    func testAgentMergePromptTargetsDieuthynoNotchAndMentionsSyncedSHA() {
        let latest = UpstreamCommit(
            sha: "abcdef1234567890abcdef1234567890abcdef12",
            message: "Fix animation timing\n\nExtra body",
            htmlURL: nil
        )
        let prompt = UpstreamUpdateManager.makeAgentMergePrompt(aheadBy: 2, latestCommit: latest)

        XCTAssertTrue(prompt.contains("2 new upstream commits"))
        XCTAssertTrue(prompt.contains("TheBoredTeam/boring.notch"))
        XCTAssertTrue(prompt.contains(UpstreamUpdateManager.lastSyncedShortSHA))
        XCTAssertTrue(prompt.contains("abcdef1"))
        XCTAssertTrue(prompt.contains("DieuthynoNotch"))
        XCTAssertTrue(prompt.contains("UpstreamUpdateManager.lastSyncedCommitSHA"))
        XCTAssertFalse(prompt.contains("orvoss/boring.notch"))
    }
}
