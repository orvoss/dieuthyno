import XCTest
@testable import DieuthynoCore

final class SMCCLIParserTests: XCTestCase {
    // MARK: - Helpers

    private func failure(_ args: [String], file: StaticString = #filePath, line: UInt = #line) -> SMCCLIParseError? {
        switch SMCCLIParser.parse(args) {
        case .success(let command):
            XCTFail("Expected failure for \(args), got \(command)", file: file, line: line)
            return nil
        case .failure(let error):
            return error
        }
    }

    // MARK: - Valid commands

    func testParsesVersion() {
        XCTAssertEqual(SMCCLIParser.parse(["--version"]), .success(.version))
    }

    func testParsesProbe() {
        XCTAssertEqual(SMCCLIParser.parse(["--probe"]), .success(.probe))
    }

    func testParsesStatus() {
        XCTAssertEqual(SMCCLIParser.parse(["--status"]), .success(.status))
    }

    func testParsesInhibitWithDefaultLimit() {
        XCTAssertEqual(
            SMCCLIParser.parse(["--inhibit"]),
            .success(.inhibit(limitPercent: BatteryLimitConfiguration.defaultLimitPercent))
        )
        XCTAssertEqual(BatteryLimitConfiguration.defaultLimitPercent, 80)
    }

    func testParsesAllow() {
        XCTAssertEqual(SMCCLIParser.parse(["--allow"]), .success(.allow))
    }

    func testParsesLimitBoundariesAndMiddle() {
        XCTAssertEqual(SMCCLIParser.parse(["--limit", "50"]), .success(.limit(limitPercent: 50)))
        XCTAssertEqual(SMCCLIParser.parse(["--limit", "80"]), .success(.limit(limitPercent: 80)))
        XCTAssertEqual(SMCCLIParser.parse(["--limit", "100"]), .success(.limit(limitPercent: 100)))
        XCTAssertEqual(SMCCLIParser.parse(["--limit", "75"]), .success(.limit(limitPercent: 75)))
    }

    func testParsesEveryLimitInRange() {
        for percent in BatteryLimitConfiguration.minLimitPercent...BatteryLimitConfiguration.maxLimitPercent {
            XCTAssertEqual(
                SMCCLIParser.parse(["--limit", String(percent)]),
                .success(.limit(limitPercent: percent))
            )
        }
    }

    // MARK: - Missing / unknown command

    func testEmptyArgumentsFail() throws {
        let error = try XCTUnwrap(failure([]))
        XCTAssertEqual(error.code, "invalid_args")
        XCTAssertEqual(error.message, SMCCLIParser.missingCommandMessage)
    }

    func testUnknownCommandFails() throws {
        let error = try XCTUnwrap(failure(["--bogus"]))
        XCTAssertEqual(error.code, "invalid_args")
        XCTAssertEqual(error.message, "Unknown command '--bogus'.")
    }

    func testCommandsWithoutDashesOrDifferentCaseAreUnknown() throws {
        XCTAssertEqual(try XCTUnwrap(failure(["version"])).message, "Unknown command 'version'.")
        XCTAssertEqual(try XCTUnwrap(failure(["--VERSION"])).message, "Unknown command '--VERSION'.")
        XCTAssertEqual(try XCTUnwrap(failure(["--limit=80"])).message, "Unknown command '--limit=80'.")
        XCTAssertEqual(try XCTUnwrap(failure([""])).message, "Unknown command ''.")
    }

    func testValueBeforeCommandIsUnknownCommand() throws {
        let error = try XCTUnwrap(failure(["80", "--limit"]))
        XCTAssertEqual(error.message, "Unknown command '80'.")
    }

    func testFullLimitRunsAsAllow() {
        XCTAssertEqual(SMCCLICommand.limit(limitPercent: 100).normalized, .allow)
        XCTAssertEqual(SMCCLICommand.limit(limitPercent: 99).normalized, .limit(limitPercent: 99))
        XCTAssertEqual(SMCCLICommand.status.normalized, .status)
    }

    // MARK: - --limit failures

    func testLimitMissingValueFails() throws {
        let error = try XCTUnwrap(failure(["--limit"]))
        XCTAssertEqual(error.code, "invalid_args")
        XCTAssertEqual(error.message, SMCCLIParser.invalidLimitMessage)
    }

    func testLimitNonIntegerValueFails() throws {
        for value in ["abc", "80.5", "", " ", "80%", "eighty", "0x50", "1e2"] {
            let error = try XCTUnwrap(failure(["--limit", value]), "value: '\(value)'")
            XCTAssertEqual(error.message, SMCCLIParser.invalidLimitMessage, "value: '\(value)'")
        }
    }

    func testLimitOutOfRangeFails() throws {
        for value in ["49", "101", "0", "-1", "-80", "1000", "99999999999999999999"] {
            let error = try XCTUnwrap(failure(["--limit", value]), "value: '\(value)'")
            XCTAssertEqual(error.code, "invalid_args", "value: '\(value)'")
            XCTAssertEqual(error.message, SMCCLIParser.invalidLimitMessage, "value: '\(value)'")
        }
    }

    func testLimitWithExtraTrailingArgumentsFails() throws {
        XCTAssertEqual(try XCTUnwrap(failure(["--limit", "80", "90"])).message, SMCCLIParser.invalidLimitMessage)
        XCTAssertEqual(try XCTUnwrap(failure(["--limit", "80", "--probe"])).message, SMCCLIParser.invalidLimitMessage)
    }

    func testInvalidLimitMessageMentionsBounds() {
        XCTAssertTrue(SMCCLIParser.invalidLimitMessage.contains("50"))
        XCTAssertTrue(SMCCLIParser.invalidLimitMessage.contains("100"))
    }

    // MARK: - Extra arguments on single-flag commands

    func testSingleFlagCommandsRejectTrailingArguments() throws {
        let flags = ["--version", "--probe", "--status", "--inhibit", "--allow"]
        for flag in flags {
            let error = try XCTUnwrap(failure([flag, "extra"]), "flag: \(flag)")
            XCTAssertEqual(error.code, "invalid_args", "flag: \(flag)")
            XCTAssertEqual(error.message, "Unexpected arguments for \(flag).", "flag: \(flag)")

            let many = try XCTUnwrap(failure([flag, "a", "b"]), "flag: \(flag)")
            XCTAssertEqual(many.message, "Unexpected arguments for \(flag).", "flag: \(flag)")
        }
    }

    func testInhibitDoesNotAcceptLimitValue() throws {
        let error = try XCTUnwrap(failure(["--inhibit", "80"]))
        XCTAssertEqual(error.message, "Unexpected arguments for --inhibit.")
    }

    // MARK: - Types

    func testParseErrorIsEquatable() {
        let a = SMCCLIParseError(code: "invalid_args", message: "m")
        XCTAssertEqual(a, SMCCLIParseError(code: "invalid_args", message: "m"))
        XCTAssertNotEqual(a, SMCCLIParseError(code: "other", message: "m"))
        XCTAssertNotEqual(a, SMCCLIParseError(code: "invalid_args", message: "n"))
    }

    func testCommandEquality() {
        XCTAssertEqual(SMCCLICommand.limit(limitPercent: 60), .limit(limitPercent: 60))
        XCTAssertNotEqual(SMCCLICommand.limit(limitPercent: 60), .limit(limitPercent: 61))
        XCTAssertNotEqual(SMCCLICommand.limit(limitPercent: 80), .inhibit(limitPercent: 80))
    }

    func testMissingCommandMessageListsAllCommands() {
        let message = SMCCLIParser.missingCommandMessage
        for flag in ["--version", "--probe", "--status", "--inhibit", "--limit", "--allow"] {
            XCTAssertTrue(message.contains(flag), "Missing command message should mention \(flag)")
        }
    }
}
