import Foundation

/// Reads and removes the legacy macOS TCC feature flag override for the System & App Protection
/// Override menu bar indicator (`AX_TRANSPARENCY_INDICATOR`). macOS honoured it only in the 27.3
/// beta 2 and ignores it from beta 3 on; dieuthyno keeps this only to detect and clean up the flag
/// an earlier version wrote.
public enum ProtectionIndicatorFlag {
    public static let domainDirectoryPath = "/Library/Preferences/FeatureFlags/Domain"
    public static let plistPath = "/Library/Preferences/FeatureFlags/Domain/TCC.plist"
    public static let domainPathForDefaults = "/Library/Preferences/FeatureFlags/Domain/TCC"
    public static let flagKey = "AX_TRANSPARENCY_INDICATOR"
    public static let enabledSubkey = "Enabled"

    /// Returns `true` when the plist explicitly disables `AX_TRANSPARENCY_INDICATOR`
    /// (`AX_TRANSPARENCY_INDICATOR.Enabled == false`).
    public static func isIndicatorHidden(inPlistData data: Data) -> Bool {
        guard let root = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any],
        let flagDict = root[flagKey] as? [String: Any],
        let enabled = flagDict[enabledSubkey] as? Bool else {
            return false
        }
        return !enabled
    }

    /// Reads `plistURL` directly (non-privileged) and returns whether the indicator is hidden.
    public static func isIndicatorHidden(at plistURL: URL = URL(fileURLWithPath: plistPath)) -> Bool {
        guard let data = try? Data(contentsOf: plistURL) else {
            return false
        }
        return isIndicatorHidden(inPlistData: data)
    }

    /// Builds the privileged shell command that hides or restores the menu bar indicator.
    public static func shellCommand(hideIndicator: Bool) -> String {
        let quotedDir = PrivilegedScriptRunner.shellSingleQuoted(domainDirectoryPath)
        let quotedDomain = PrivilegedScriptRunner.shellSingleQuoted(domainPathForDefaults)
        let quotedPlist = PrivilegedScriptRunner.shellSingleQuoted(plistPath)

        if hideIndicator {
            return "/bin/mkdir -p \(quotedDir) && /usr/bin/defaults write \(quotedDomain) \(flagKey) -dict \(enabledSubkey) -bool false && /bin/chmod 644 \(quotedPlist)"
        } else {
            return "if [ -f \(quotedPlist) ]; then /usr/bin/defaults delete \(quotedDomain) \(flagKey) 2>/dev/null || true; fi"
        }
    }

    /// Human-readable Terminal equivalent for display or manual execution.
    public static func terminalCommand(hideIndicator: Bool) -> String {
        if hideIndicator {
            return """
            sudo mkdir -p \(domainDirectoryPath)
            sudo defaults write \(domainPathForDefaults) \(flagKey) -dict \(enabledSubkey) -bool false
            """
        } else {
            return "sudo defaults delete \(domainPathForDefaults) \(flagKey)"
        }
    }
}
