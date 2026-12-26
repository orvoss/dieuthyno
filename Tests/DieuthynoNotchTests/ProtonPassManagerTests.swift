import XCTest
@testable import DieuthynoNotch

@MainActor
final class ProtonPassManagerTests: XCTestCase {
    private let manager = ProtonPassManager.shared

    private static let itemJSON = #"""
    {"id": "item", "share_id": "share", "content": {"title": "Server", "content": {"Custom": {"sections": [
        {"section_name": "Login", "section_fields": [{"name": "PIN", "content": {"Hidden": "1111"}}]},
        {"section_name": "Login", "section_fields": [{"name": "PIN", "content": {"Hidden": "2222"}}]}
    ]}}}}
    """#

    private func makeDetail() throws -> ProtonPassItemDetail {
        try ProtonPassJSONParser.parseItemDetail(
            from: Data(Self.itemJSON.utf8), vaultNameOverride: "Vault", shareIdOverride: nil
        )
    }

    override func setUp() async throws {
        manager.invalidateSession()
        // Keeps `refresh` from running, so no test reaches a real pass-cli.
        manager.isAppLocked = true
        manager.isTabActive = false
        manager.detailsCache = [:]
        manager.actionStatus = nil
        manager.detectedCLIPath = "/usr/bin/true"
    }

    override func tearDown() async throws {
        manager.invalidateSession()
        manager.secretRetention = .seconds(120)
        manager.isTabActive = false
        manager.detailsCache = [:]
        manager.actionStatus = nil
        manager.signOutError = nil
        manager.authState = .idle
        manager.isAppLocked = false
        manager.detectedCLIPath = nil
    }

    func testSecretsAreDroppedAfterTheTabCloses() async throws {
        let detail = try makeDetail()
        manager.secretRetention = .milliseconds(200)
        manager.isTabActive = true
        manager.detailsCache = [detail.id: detail]

        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(manager.detailsCache.isEmpty, "Secrets stay available while the tab is open")

        manager.handleTabHidden()
        XCTAssertFalse(manager.detailsCache.isEmpty)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(manager.detailsCache.isEmpty)
    }

    func testSecretsLoadedInTheBackgroundAreDroppedToo() async throws {
        let detail = try makeDetail()
        manager.secretRetention = .milliseconds(100)
        manager.detailsCache = [detail.id: detail]

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(manager.detailsCache.isEmpty)
    }

    func testNewActionDoesNotCancelAnEarlierOne() async {
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        var outcomes: [String: Bool] = [:]

        manager.performMutation(progress: "1", success: "First done", onFinish: {
            outcomes["first"] = $0
            first.fulfill()
        }) { _, _ in
            try await Task.sleep(for: .milliseconds(200))
            return nil
        }
        manager.performMutation(progress: "2", success: "Second done", onFinish: {
            outcomes["second"] = $0
            second.fulfill()
        }) { _, _ in nil }

        await fulfillment(of: [first, second], timeout: 5)
        XCTAssertEqual(outcomes, ["first": true, "second": true])
        XCTAssertEqual(manager.actionStatus?.message, "Second done")
        XCTAssertTrue(manager.mutationTasks.isEmpty)
    }

    func testFailureStaysVisibleWhenAQueuedActionSucceeds() async {
        let first = expectation(description: "first")
        let second = expectation(description: "second")

        manager.performMutation(progress: "1", success: "First done", onFinish: { _ in first.fulfill() }) { _, _ in
            throw ProtonPassCLIError.commandFailed("Couldn't pin")
        }
        manager.performMutation(progress: "2", success: "Second done", onFinish: { _ in second.fulfill() }) { _, _ in
            try await Task.sleep(for: .milliseconds(200))
            return nil
        }

        await fulfillment(of: [first, second], timeout: 5)
        XCTAssertEqual(manager.actionStatus?.kind, .failure)
    }

    func testFailedSignOutKeepsTheSession() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("pass-cli-\(UUID().uuidString)")
        try Data("#!/bin/sh\necho 'server said no' >&2\nexit 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        manager.detectedCLIPath = script.path
        manager.authState = .authenticated

        manager.logout()
        await manager.logoutTask?.value

        XCTAssertEqual(manager.authState, .authenticated)
        XCTAssertNotNil(manager.signOutError)
    }

    func testSameNamedSectionsHaveDistinctFieldIDs() throws {
        let fields = try makeDetail().extraFields
        XCTAssertEqual(fields.map(\.value), ["1111", "2222"])
        XCTAssertEqual(Set(fields.map(\.id)).count, 2)
    }
}
