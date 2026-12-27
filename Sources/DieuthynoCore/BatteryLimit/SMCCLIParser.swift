import Foundation

/// Parsed CLI command for the privileged `dieuthyno-smc` battery charge-limit helper.
public enum SMCCLICommand: Equatable, Sendable {
    case version
    case probe
    case status
    case inhibit(limitPercent: Int)
    case limit(limitPercent: Int)
    case allow

    /// A 100% limit means "no limit". Backends without a charge target would inhibit instead,
    /// so it has to run as `--allow`.
    public var normalized: SMCCLICommand {
        self == .limit(limitPercent: BatteryLimitConfiguration.maxLimitPercent) ? .allow : self
    }
}

/// Validation failure returned by `SMCCLIParser.parse(_:)`.
public struct SMCCLIParseError: Error, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Pure, hardware-independent argument parser for `dieuthyno-smc`.
public enum SMCCLIParser {
    public static let missingCommandMessage =
        "Missing command. Use --version, --probe, --status, --inhibit, --limit <50-100>, or --allow."
    public static let invalidLimitMessage =
        "Invalid limit percentage. Expected an integer between \(BatteryLimitConfiguration.minLimitPercent) and \(BatteryLimitConfiguration.maxLimitPercent)."

    /// Parses CLI arguments (excluding `argv[0]`) into a validated `SMCCLICommand`.
    public static func parse(_ args: [String]) -> Result<SMCCLICommand, SMCCLIParseError> {
        guard let command = args.first else {
            return .failure(SMCCLIParseError(code: "invalid_args", message: missingCommandMessage))
        }

        switch command {
        case "--version":
            guard args.count == 1 else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: "Unexpected arguments for --version."))
            }
            return .success(.version)

        case "--probe":
            guard args.count == 1 else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: "Unexpected arguments for --probe."))
            }
            return .success(.probe)

        case "--status":
            guard args.count == 1 else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: "Unexpected arguments for --status."))
            }
            return .success(.status)

        case "--inhibit":
            guard args.count == 1 else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: "Unexpected arguments for --inhibit."))
            }
            return .success(.inhibit(limitPercent: BatteryLimitConfiguration.defaultLimitPercent))

        case "--limit":
            guard args.count == 2,
                  let parsed = Int(args[1]),
                  parsed >= BatteryLimitConfiguration.minLimitPercent,
                  parsed <= BatteryLimitConfiguration.maxLimitPercent
            else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: invalidLimitMessage))
            }
            return .success(.limit(limitPercent: parsed))

        case "--allow":
            guard args.count == 1 else {
                return .failure(SMCCLIParseError(code: "invalid_args", message: "Unexpected arguments for --allow."))
            }
            return .success(.allow)

        default:
            return .failure(SMCCLIParseError(code: "invalid_args", message: "Unknown command '\(command)'."))
        }
    }
}
