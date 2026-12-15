import Foundation

public enum PrivilegedScriptError: LocalizedError, Sendable {
    case authorizationCancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .authorizationCancelled:
            return "Administrator authorization was cancelled."
        case .failed(let message):
            return message
        }
    }
}

/// Shared quoting and administrator-privileged shell execution helpers.
/// Deduplicates AppleScript / shell escaping previously copied across `AccessibilityPermissionManager`
/// and `BatteryHelperManager`.
public enum PrivilegedScriptRunner {
    /// Wraps `string` in POSIX single quotes, escaping embedded single quotes safely.
    public static func shellSingleQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Wraps `string` in AppleScript double quotes, escaping backslashes, quotes, and newlines.
    public static func appleScriptQuoted(_ string: String) -> String {
        let escaped = string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// Runs `shellScript` with macOS administrator privileges via `NSAppleScript` off the main thread.
    @discardableResult
    public static func runPrivilegedShellScript(
        _ shellScript: String,
        fallbackErrorMessage: String = "Administrator command failed."
    ) async throws -> String {
        let appleScriptSource = "do shell script \(appleScriptQuoted(shellScript)) with administrator privileges"

        return try await Task.detached(priority: .userInitiated) {
            var errorDict: NSDictionary?
            guard let script = NSAppleScript(source: appleScriptSource) else {
                throw PrivilegedScriptError.failed("Could not prepare administrator authorization prompt.")
            }
            let output = script.executeAndReturnError(&errorDict)
            if let errorDict {
                let errorNumber = (errorDict[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                if errorNumber == -128 {
                    throw PrivilegedScriptError.authorizationCancelled
                }
                let message = (errorDict[NSAppleScript.errorMessage] as? String) ?? fallbackErrorMessage
                throw PrivilegedScriptError.failed(message)
            }
            return output.stringValue ?? ""
        }.value
    }
}
