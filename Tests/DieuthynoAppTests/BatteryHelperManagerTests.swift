import Foundation
import XCTest
@testable import DieuthynoApp

final class BatteryHelperManagerTests: XCTestCase {
    private func decode(_ json: String) throws -> SMCHelperResult {
        try JSONDecoder().decode(SMCHelperResult.self, from: Data(json.utf8))
    }

    // MARK: SMCHelperResult decoding

    func testDecodesOKProbePayload() throws {
        let result = try decode("""
        {
            "ok": true,
            "helperVersion": 2,
            "strategy": "CHTE",
            "enforcesHardwareTarget": true
        }
        """)

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.helperVersion, 2)
        XCTAssertEqual(result.strategy, "CHTE")
        XCTAssertEqual(result.enforcesHardwareTarget, true)
        XCTAssertNil(result.inhibited)
        XCTAssertNil(result.activeLimitPercent)
        XCTAssertNil(result.error)
        XCTAssertNil(result.errorCode)
    }

    func testDecodesOKStatusPayload() throws {
        let result = try decode("""
        {
            "ok": true,
            "helperVersion": 2,
            "strategy": "BCLM",
            "inhibited": true,
            "activeLimitPercent": 80,
            "enforcesHardwareTarget": false
        }
        """)

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.strategy, "BCLM")
        XCTAssertEqual(result.inhibited, true)
        XCTAssertEqual(result.activeLimitPercent, 80)
        XCTAssertEqual(result.enforcesHardwareTarget, false)
    }

    func testDecodesMinimalOKPayload() throws {
        let result = try decode(#"{"ok": true}"#)

        XCTAssertTrue(result.ok)
        XCTAssertNil(result.helperVersion)
        XCTAssertNil(result.strategy)
        XCTAssertNil(result.inhibited)
        XCTAssertNil(result.activeLimitPercent)
        XCTAssertNil(result.enforcesHardwareTarget)
        XCTAssertNil(result.error)
        XCTAssertNil(result.errorCode)
    }

    func testDecodesAllowChargingPayload() throws {
        let result = try decode(#"{"ok": true, "helperVersion": 2, "inhibited": false}"#)

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.inhibited, false)
        XCTAssertNil(result.activeLimitPercent)
    }

    func testDecodesErrorPayload() throws {
        let result = try decode("""
        {
            "ok": false,
            "error": "SMC key not found",
            "errorCode": "smc_key_missing"
        }
        """)

        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.error, "SMC key not found")
        XCTAssertEqual(result.errorCode, "smc_key_missing")
        XCTAssertNil(result.helperVersion)
        XCTAssertNil(result.strategy)
    }

    func testDecodesErrorPayloadWithoutCode() throws {
        let result = try decode(#"{"ok": false, "error": "Permission denied"}"#)

        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.error, "Permission denied")
        XCTAssertNil(result.errorCode)
    }

    func testIgnoresUnknownKeys() throws {
        let result = try decode(#"{"ok": true, "futureField": {"nested": [1, 2, 3]}, "helperVersion": 3}"#)

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.helperVersion, 3)
    }

    func testDecodingFailsWithoutOKField() {
        XCTAssertThrowsError(try decode(#"{"helperVersion": 2}"#))
    }

    func testDecodingFailsOnWrongFieldType() {
        XCTAssertThrowsError(try decode(#"{"ok": "yes"}"#))
        XCTAssertThrowsError(try decode(#"{"ok": true, "helperVersion": "two"}"#))
    }

    func testDecodingFailsOnNonJSONOutput() {
        XCTAssertThrowsError(try decode("sudo: a password is required"))
    }

    // MARK: BatteryHelperError

    func testErrorDescriptionsForAllCases() {
        XCTAssertEqual(
            BatteryHelperError.bundledHelperMissing.errorDescription,
            "The bundled dieuthyno-smc helper is missing from this app build."
        )
        XCTAssertEqual(
            BatteryHelperError.helperNotInstalled.errorDescription,
            "Battery control helper is not installed yet."
        )
        XCTAssertEqual(
            BatteryHelperError.authorizationCancelled.errorDescription,
            "Administrator authorization was cancelled."
        )
        XCTAssertEqual(
            BatteryHelperError.installFailed("Copy failed: disk full").errorDescription,
            "Copy failed: disk full"
        )
        XCTAssertEqual(
            BatteryHelperError.commandFailed("SMC write rejected", code: "smc_write").errorDescription,
            "SMC write rejected"
        )
        XCTAssertEqual(
            BatteryHelperError.commandFailed("No code", code: nil).errorDescription,
            "No code"
        )
    }

    func testLocalizedDescriptionUsesErrorDescription() {
        let errors: [BatteryHelperError] = [
            .bundledHelperMissing,
            .helperNotInstalled,
            .authorizationCancelled,
            .installFailed("install detail"),
            .commandFailed("command detail", code: "code")
        ]
        for error in errors {
            XCTAssertEqual(error.localizedDescription, error.errorDescription)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    // MARK: BatteryHelperManager constants

    func testHelperConstants() {
        XCTAssertEqual(BatteryHelperManager.expectedHelperVersion, 2)
        XCTAssertEqual(
            BatteryHelperManager.installedHelperPath,
            "/Library/PrivilegedHelperTools/com.orvoss.dieuthyno-smc"
        )
        XCTAssertEqual(BatteryHelperManager.legacyInstalledHelperPath, "/usr/local/libexec/dieuthyno-smc")
        XCTAssertEqual(BatteryHelperManager.sudoersPath, "/etc/sudoers.d/dieuthyno-smc")
    }

    func testPathsAreAbsoluteAndDistinct() {
        let paths = [
            BatteryHelperManager.installedHelperPath,
            BatteryHelperManager.legacyInstalledHelperPath,
            BatteryHelperManager.sudoersPath
        ]
        for path in paths {
            XCTAssertTrue(path.hasPrefix("/"), "\(path) must be absolute")
        }
        XCTAssertEqual(Set(paths).count, paths.count)
    }

    func testVersionCacheIsEmptyWhenHelperIsNotInstalled() {
        let manager = BatteryHelperManager()
        // Only assert the "not installed" path so the test never spawns the privileged helper on a dev Mac.
        guard !manager.isHelperInstalled else { return }

        XCTAssertNil(manager.cachedInstalledHelperVersion())
        XCTAssertNil(manager.installedHelperVersion())
    }

    func testFetchInstalledHelperVersionIsNilWhenHelperIsNotInstalled() async {
        let manager = BatteryHelperManager()
        guard !manager.isHelperInstalled else { return }

        let version = await manager.fetchInstalledHelperVersion()
        XCTAssertNil(version)
    }
}
