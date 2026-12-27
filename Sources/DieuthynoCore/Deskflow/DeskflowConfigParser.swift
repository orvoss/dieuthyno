import Foundation

/// Validated launch specification for running headless `deskflow-core`.
public struct DeskflowCoreLaunchPlan: Equatable, Sendable {
    public let role: DeskflowRole
    public let arguments: [String]

    public init(role: DeskflowRole, arguments: [String]) {
        self.role = role
        self.arguments = arguments
    }
}

/// Validation errors when building CLI arguments for headless `deskflow-core`.
public enum DeskflowCoreLaunchError: Error, Equatable, Sendable {
    case unconfiguredRole
    case missingServerAddress
    case missingServerConfig

    public var userMessage: String {
        switch self {
        case .unconfiguredRole:
            return "Configure Deskflow as Server or Client first (or set a Role Override in Settings)."
        case .missingServerAddress:
            return "Set a Server Address in Deskflow or Settings before starting headless Client mode."
        case .missingServerConfig:
            return "Headless Server mode requires a Deskflow server layout config file. Set one in Deskflow or Settings."
        }
    }
}

/// Pure-Swift parser for Deskflow's macOS plist preferences, Qt INI `Deskflow.conf`,
/// Synergy/Deskflow screen layout sections, `deskflow-core` CLI arguments, and status formatting.
public enum DeskflowConfigParser {
    public static let bundleIdentifier = "org.deskflow.deskflow"
    public static let defaultPort = 24800
    public static let coreExecutableName = "deskflow-core"
    public static let releasesURLString = "https://github.com/deskflow/deskflow/releases/latest"

    // MARK: - Permission Error Detection

    /// Returns `true` when `error` (or its underlying error chain) indicates a file-read
    /// permission denial (`CocoaError.fileReadNoPermission` or POSIX `EPERM` / `EACCES`),
    /// such as macOS App Data privacy blocking access to Deskflow's preferences.
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let nsError = current else { return false }
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == CocoaError.fileReadNoPermission.rawValue {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain,
               nsError.code == Int(POSIXErrorCode.EPERM.rawValue)
                || nsError.code == Int(POSIXErrorCode.EACCES.rawValue) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Deskflow.conf (INI + Synergy Layout) Parser

    private enum BlockSection {
        case screens
        case links
        case aliases
        case options
        case unknown
    }

    /// Parses Deskflow's `Deskflow.conf` containing Qt INI sections (`[core]`, `[gui]`, …),
    /// Synergy/Deskflow screen layout blocks (`section: screens`, `links`, `aliases`, `options`),
    /// or both in the same file.
    public static func parseConf(_ text: String) -> DeskflowParsedSettings {
        var iniValues: [String: String] = [:]
        var layout = DeskflowScreenLayout()

        var currentINISection: String?
        var currentBlock: BlockSection?
        var currentBlockSubject: String?
        var seenScreens: Set<String> = []

        for rawLine in text.components(separatedBy: .newlines) {
            let line = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            // Handle Synergy/Deskflow `section: <name>` ... `end` blocks.
            if let activeBlock = currentBlock {
                if line.lowercased() == "end" {
                    currentBlock = nil
                    currentBlockSubject = nil
                    continue
                }
                parseBlockLine(
                    line,
                    in: activeBlock,
                    subject: &currentBlockSubject,
                    seenScreens: &seenScreens,
                    layout: &layout
                )
                continue
            }

            if let block = parseBlockHeader(line) {
                currentBlock = block
                currentBlockSubject = nil
                continue
            }

            // Handle Qt INI `[section]` headers.
            if line.hasPrefix("[") && line.hasSuffix("]") && line.count >= 2 {
                let inner = line.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                currentINISection = inner.isEmpty ? nil : inner.lowercased()
                continue
            }

            // Handle INI `key = value` pairs.
            if let equalsIndex = line.firstIndex(of: "=") {
                let rawKey = line[..<equalsIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                let rawValue = line[line.index(after: equalsIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawKey.isEmpty else { continue }

                let cleanedValue = unquote(rawValue)
                if isSerializedQtBlob(cleanedValue) { continue }

                let normalizedKey = normalizeKey(rawKey)
                iniValues[normalizedKey] = cleanedValue
                if let section = currentINISection {
                    iniValues["\(section).\(normalizedKey)"] = cleanedValue
                }
            }
        }

        return buildSettings(fromNormalizedStrings: iniValues, layout: layout)
    }

    // MARK: - macOS Plist Parser

    /// Parses raw XML or binary `.plist` bytes (`~/Library/Preferences/org.deskflow.deskflow.plist`).
    public static func parse(plistData: Data) -> DeskflowParsedSettings? {
        guard let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = object as? [String: Any]
        else {
            return nil
        }
        return parse(plistDictionary: dictionary)
    }

    /// Parses a preference dictionary from `PropertyListSerialization` or `UserDefaults`.
    public static func parse(plistDictionary: [String: Any]) -> DeskflowParsedSettings {
        var flattened: [String: Any] = [:]
        flattenDictionary(plistDictionary, prefix: nil, depth: 0, into: &flattened)

        var stringValues: [String: String] = [:]
        for (key, value) in flattened {
            if let string = stringifyPlistValue(value) {
                stringValues[key] = string
            }
        }
        return buildSettings(fromNormalizedStrings: stringValues, layout: DeskflowScreenLayout())
    }

    // MARK: - Merging Settings Sources

    /// Merges Deskflow settings from plist, `Deskflow.conf`, and an optional external server layout config.
    /// Later non-empty sources take precedence over earlier ones.
    public static func merge(
        plist: DeskflowParsedSettings?,
        conf: DeskflowParsedSettings?,
        serverLayoutConf: DeskflowParsedSettings? = nil
    ) -> DeskflowParsedSettings {
        var result = plist ?? DeskflowParsedSettings()

        if let conf {
            if conf.role != .unconfigured {
                result.role = conf.role
            }
            if let screenName = trimmedNonEmpty(conf.screenName) {
                result.screenName = screenName
            }
            if let serverAddress = trimmedNonEmpty(conf.serverAddress) {
                result.serverAddress = serverAddress
            }
            if let bindInterface = trimmedNonEmpty(conf.bindInterface) {
                result.bindInterface = bindInterface
            }
            if let port = conf.configuredPort {
                result.configuredPort = port
            }
            if let tls = conf.tlsEnabled {
                result.tlsEnabled = tls
            }
            if let flag = conf.explicitUseExternalConfig {
                result.useExternalConfig = flag
                result.explicitUseExternalConfig = flag
            } else if conf.useExternalConfig {
                result.useExternalConfig = true
            }
            if let externalPath = trimmedNonEmpty(conf.externalConfigPath) {
                result.externalConfigPath = externalPath
            }
            if !conf.layout.isEmpty {
                result.layout = conf.layout
            }
        }

        if let serverLayoutConf, !serverLayoutConf.layout.isEmpty {
            result.layout = serverLayoutConf.layout
            if result.role == .unconfigured && !serverLayoutConf.layout.screens.isEmpty {
                result.role = .server
            }
        }

        // Final role inference if still unconfigured.
        if result.role == .unconfigured {
            if !result.layout.screens.isEmpty && trimmedNonEmpty(result.serverAddress) == nil {
                result.role = .server
            } else if trimmedNonEmpty(result.serverAddress) != nil {
                result.role = .client
            }
        }

        return result
    }

    /// Tilde-expanded external server layout path, only when external config is turned on.
    public static func enabledExternalConfigPath(in settings: DeskflowParsedSettings) -> String? {
        guard settings.useExternalConfig, let path = trimmedNonEmpty(settings.externalConfigPath) else {
            return nil
        }
        return (path as NSString).expandingTildeInPath
    }

    // MARK: - Headless deskflow-core CLI Argument Builder

    /// Builds deterministic CLI arguments for `<Deskflow.app>/Contents/MacOS/deskflow-core`.
    public static func buildCoreArguments(
        settings: DeskflowParsedSettings,
        configuration: DeskflowConfiguration,
        resolvedServerConfigPath: String? = nil,
        fallbackScreenName: String? = nil
    ) -> Result<DeskflowCoreLaunchPlan, DeskflowCoreLaunchError> {
        let role = configuration.effectiveRole(detected: settings.role)
        guard role != .unconfigured else {
            return .failure(.unconfiguredRole)
        }

        let screenName = configuration.effectiveScreenName(
            detected: settings.screenName,
            fallback: fallbackScreenName
        )
        let port = settings.port

        switch role {
        case .server:
            let configPath = trimmedNonEmpty(configuration.customServerConfigPath)
                ?? trimmedNonEmpty(resolvedServerConfigPath)
                ?? (settings.useExternalConfig ? trimmedNonEmpty(settings.externalConfigPath) : nil)

            guard let configPath else {
                return .failure(.missingServerConfig)
            }

            var args: [String] = ["server"]
            if let screenName {
                args += ["--name", screenName]
            }
            let bindAddress = formatServerBindAddress(interface: settings.bindInterface, port: port)
            args += ["--address", bindAddress]
            args += ["--config", configPath]
            if let tlsEnabled = settings.tlsEnabled {
                args.append(tlsEnabled ? "--enable-crypto" : "--disable-crypto")
            }
            return .success(DeskflowCoreLaunchPlan(role: .server, arguments: args))

        case .client:
            guard let serverAddress = configuration.effectiveServerAddress(detected: settings.serverAddress) else {
                return .failure(.missingServerAddress)
            }

            var args: [String] = ["client"]
            if let screenName {
                args += ["--name", screenName]
            }
            if let tlsEnabled = settings.tlsEnabled {
                args.append(tlsEnabled ? "--enable-crypto" : "--disable-crypto")
            }
            args.append(formatClientServerTarget(address: serverAddress, port: port))
            return .success(DeskflowCoreLaunchPlan(role: .client, arguments: args))

        case .unconfigured:
            return .failure(.unconfiguredRole)
        }
    }

    /// Formats the bind address for `deskflow-core server --address`.
    /// Preserves an explicit `:port`, `host:port`, or `[ipv6]:port` when already provided.
    public static func formatServerBindAddress(interface: String?, port: Int) -> String {
        guard let host = trimmedNonEmpty(interface) else {
            return ":\(port)"
        }
        if host.hasPrefix(":"),
           let existingPort = Int(host.dropFirst()),
           (1...65535).contains(existingPort) {
            return host
        }
        if host.hasPrefix("[") {
            if let closingBracket = host.firstIndex(of: "]") {
                let remainder = host[host.index(after: closingBracket)...]
                if remainder.hasPrefix(":"),
                   let existingPort = Int(remainder.dropFirst()),
                   (1...65535).contains(existingPort) {
                    return host
                }
            }
            return "\(host):\(port)"
        }
        let colonCount = host.filter { $0 == ":" }.count
        if colonCount == 1,
           let colonIndex = host.firstIndex(of: ":"),
           let existingPort = Int(host[host.index(after: colonIndex)...]),
           (1...65535).contains(existingPort) {
            return host
        }
        if colonCount > 1 {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }

    /// Formats the target server address argument for `deskflow-core client <target>`.
    public static func formatClientServerTarget(address: String, port: Int) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            // Bracketed IPv6: check if `:port` already follows `]`.
            if let closingBracket = trimmed.firstIndex(of: "]") {
                let remainder = trimmed[trimmed.index(after: closingBracket)...]
                if remainder.hasPrefix(":") && remainder.count > 1 {
                    return trimmed
                }
            }
            return "\(trimmed):\(port)"
        }

        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount == 1,
           let colonIndex = trimmed.firstIndex(of: ":"),
           let existingPort = Int(trimmed[trimmed.index(after: colonIndex)...]),
           (1...65535).contains(existingPort) {
            return trimmed
        }
        if colonCount > 1 {
            // Unbracketed IPv6 literal.
            return "[\(trimmed)]:\(port)"
        }
        return "\(trimmed):\(port)"
    }

    // MARK: - Status & Menu Bar Formatting

    /// Produces a compact, human-readable status line for the popover header and `BoringNotchBridge`.
    public static func formatStatusLine(
        snapshot: DeskflowStatusSnapshot,
        configuration: DeskflowConfiguration
    ) -> String {
        if !configuration.isEnabled {
            return "Off"
        }
        if !snapshot.isInstalled {
            return "Deskflow not installed"
        }

        let role = configuration.effectiveRole(detected: snapshot.settings.role)
        let serverAddress = configuration.effectiveServerAddress(detected: snapshot.settings.serverAddress)

        switch snapshot.runState {
        case .stopped:
            switch role {
            case .server:
                return "Stopped · Server"
            case .client:
                return "Stopped · Client"
            case .unconfigured:
                return "Stopped"
            }

        case .runningApp:
            switch role {
            case .server:
                let count = snapshot.settings.layout.screens.count
                if count > 0 {
                    return "Server · App · \(count) \(count == 1 ? "screen" : "screens")"
                }
                return "Server · App"
            case .client:
                if let serverAddress {
                    return "Client · \(serverAddress)"
                }
                return "Client · App"
            case .unconfigured:
                return "Running · App"
            }

        case .runningHeadlessCore:
            switch role {
            case .server:
                let count = snapshot.settings.layout.screens.count
                if count > 0 {
                    return "Server · Headless · \(count) \(count == 1 ? "screen" : "screens")"
                }
                return "Server · Headless"
            case .client:
                if let serverAddress {
                    return "Client · \(serverAddress)"
                }
                return "Client · Headless"
            case .unconfigured:
                return "Running · Headless"
            }
        }
    }

    /// Produces the compact text shown next to Deskflow's SF Symbol when pinned in the menu bar.
    /// Returns `nil` when disabled or configured for icon-only presentation.
    public static func formatMenuBarTitle(
        snapshot: DeskflowStatusSnapshot,
        configuration: DeskflowConfiguration
    ) -> String? {
        guard configuration.isEnabled, configuration.menuBarLabelStyle == .compactStatus else {
            return nil
        }
        guard snapshot.isInstalled, snapshot.runState.isRunning else {
            return "Off"
        }
        let role = configuration.effectiveRole(detected: snapshot.settings.role)
        return role.compactMenuBarLabel
    }

    // MARK: - Private Block Parsing

    private static func parseBlockHeader(_ line: String) -> BlockSection? {
        let lower = line.lowercased()
        guard lower.hasPrefix("section:") else { return nil }
        let name = lower.dropFirst("section:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "screens": return .screens
        case "links": return .links
        case "aliases": return .aliases
        case "options": return .options
        default: return .unknown
        }
    }

    private static func parseBlockLine(
        _ line: String,
        in block: BlockSection,
        subject: inout String?,
        seenScreens: inout Set<String>,
        layout: inout DeskflowScreenLayout
    ) {
        switch block {
        case .screens:
            if line.hasSuffix(":") && !line.contains("=") {
                let name = String(line.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    subject = name
                    if seenScreens.insert(name).inserted {
                        layout.screens.append(name)
                    }
                }
            }

        case .links:
            if line.hasSuffix(":") && !line.contains("=") {
                let name = String(line.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    subject = name
                    if seenScreens.insert(name).inserted {
                        layout.screens.append(name)
                    }
                }
            } else if let source = subject, let equalsIndex = line.firstIndex(of: "=") {
                let leftSide = line[..<equalsIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                let rightSide = line[line.index(after: equalsIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsedLink = parseLinkEntry(source: source, lhs: leftSide, rhs: rightSide) {
                    layout.links.append(parsedLink)
                }
            }

        case .aliases:
            if line.hasSuffix(":") && !line.contains("=") {
                let name = String(line.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    subject = name
                }
            } else if let canonical = subject, !line.contains("=") {
                var existing = layout.aliases[canonical] ?? []
                if !existing.contains(line) {
                    existing.append(line)
                    layout.aliases[canonical] = existing
                }
            }

        case .options:
            if let equalsIndex = line.firstIndex(of: "=") {
                let key = line[..<equalsIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = unquote(line[line.index(after: equalsIndex)...].trimmingCharacters(in: .whitespacesAndNewlines))
                if !key.isEmpty {
                    layout.options[key] = value
                }
            }

        case .unknown:
            break
        }
    }

    private static func parseLinkEntry(source: String, lhs: String, rhs: String) -> DeskflowScreenLink? {
        // lhs can be `right` or `left(0,50)`; rhs can be `desktop` or `desktop(0,50)`.
        let directionPart: String
        let rangePart: String?
        if let parenStart = lhs.firstIndex(of: "(") {
            directionPart = String(lhs[..<parenStart]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            rangePart = String(lhs[parenStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            directionPart = lhs.lowercased()
            rangePart = nil
        }

        guard let direction = DeskflowLinkDirection(rawValue: directionPart) else {
            return nil
        }

        let targetName: String
        if let parenStart = rhs.firstIndex(of: "(") {
            targetName = String(rhs[..<parenStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            targetName = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !targetName.isEmpty else { return nil }

        return DeskflowScreenLink(
            sourceScreen: source,
            direction: direction,
            targetScreen: targetName,
            rangeDescription: rangePart
        )
    }

    // MARK: - Private INI / Plist Extraction

    private static func buildSettings(
        fromNormalizedStrings values: [String: String],
        layout: DeskflowScreenLayout
    ) -> DeskflowParsedSettings {
        var settings = DeskflowParsedSettings(layout: layout)

        settings.screenName = firstNonEmpty(in: values, keys: [
            "core.screenname",
            "core.computername",
            "general.screenname",
            "general.computername",
            "client.screenname",
            "server.screenname",
            "screenname",
            "computername"
        ])

        settings.serverAddress = firstNonEmpty(in: values, keys: [
            "client.remotehost",
            "core.remotehost",
            "core.serverhostname",
            "core.serveraddress",
            "core.serverhost",
            "general.serverhostname",
            "general.remotehost",
            "remotehost",
            "serverhostname",
            "serveraddress",
            "serverhost"
        ])

        settings.bindInterface = firstNonEmpty(in: values, keys: [
            "core.interface",
            "core.networkinterface",
            "network.interface",
            "server.interface",
            "general.interface",
            "interface",
            "networkinterface"
        ])

        if let portString = firstNonEmpty(in: values, keys: [
            "core.port",
            "network.port",
            "general.port",
            "server.port",
            "client.port",
            "port"
        ]), let port = Int(portString), (1...65535).contains(port) {
            settings.configuredPort = port
        }

        if let tlsString = firstNonEmpty(in: values, keys: [
            "security.tlsenabled",
            "core.tlsenabled",
            "core.enablecrypto",
            "core.cryptoenabled",
            "general.tlsenabled",
            "general.cryptoenabled",
            "tlsenabled",
            "enablecrypto",
            "cryptoenabled"
        ]) {
            settings.tlsEnabled = parseBool(tlsString)
        }

        if let useExtString = firstNonEmpty(in: values, keys: [
            "server.externalconfig",
            "core.useexternalconfig",
            "server.useexternalconfig",
            "general.useexternalconfig",
            "useexternalconfig",
            "externalconfig"
        ]), let parsed = parseBool(useExtString) {
            settings.useExternalConfig = parsed
            settings.explicitUseExternalConfig = parsed
        }

        settings.externalConfigPath = firstNonEmpty(in: values, keys: [
            "server.externalconfigfile",
            "core.externalconfigfile",
            "core.serverconfig",
            "core.configpath",
            "general.externalconfigfile",
            "general.configpath",
            "externalconfigfile",
            "serverconfig",
            "serverconfigpath",
            "configpath"
        ])

        // Determine operating role (Deskflow writes string names or numeric enum values 1 = Server, 2 = Client).
        if let explicitRole = firstNonEmpty(in: values, keys: [
            "core.lastrole",
            "core.coremode",
            "core.role",
            "core.mode",
            "general.lastrole",
            "general.role",
            "general.coremode",
            "lastrole",
            "coremode",
            "role"
        ]) {
            let lowered = explicitRole.lowercased()
            if lowered == "server" || lowered == "1" {
                settings.role = .server
            } else if lowered == "client" || lowered == "2" {
                settings.role = .client
            }
        }

        if settings.role == .unconfigured {
            let serverFlag = firstNonEmpty(in: values, keys: [
                "core.servermode",
                "server.enabled",
                "general.servermode",
                "servermode",
                "isserver"
            ]).flatMap(parseBool)
            let clientFlag = firstNonEmpty(in: values, keys: [
                "core.clientmode",
                "client.enabled",
                "general.clientmode",
                "clientmode",
                "isclient"
            ]).flatMap(parseBool)

            if serverFlag == true && clientFlag != true {
                settings.role = .server
            } else if clientFlag == true && serverFlag != true {
                settings.role = .client
            }
        }

        if settings.role == .unconfigured {
            if !layout.screens.isEmpty && settings.serverAddress == nil {
                settings.role = .server
            } else if settings.serverAddress != nil {
                settings.role = .client
            } else if settings.useExternalConfig && settings.externalConfigPath != nil {
                settings.role = .server
            }
        }

        return settings
    }

    private static func flattenDictionary(
        _ dictionary: [String: Any],
        prefix: String?,
        depth: Int,
        into output: inout [String: Any]
    ) {
        guard depth < 6 else { return }
        // Sort keys so flattening is completely deterministic regardless of Dictionary hash order.
        let sortedKeys = dictionary.keys.sorted()
        for rawKey in sortedKeys {
            guard let value = dictionary[rawKey] else { continue }
            let normalized = normalizeKey(rawKey)
            let fullKey = prefix.map { "\($0).\(normalized)" } ?? normalized
            if let nested = value as? [String: Any] {
                flattenDictionary(nested, prefix: fullKey, depth: depth + 1, into: &output)
            } else {
                output[fullKey] = value
                if prefix != nil && output[normalized] == nil {
                    output[normalized] = value
                }
            }
        }
    }

    private static func stringifyPlistValue(_ value: Any) -> String? {
        if let string = value as? String {
            let cleaned = unquote(string)
            return isSerializedQtBlob(cleaned) ? nil : cleaned
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if let bool = value as? Bool {
            return bool ? "true" : "false"
        }
        if let int = value as? Int {
            return String(int)
        }
        return nil
    }

    private static func firstNonEmpty(in values: [String: String], keys: [String]) -> String? {
        for key in keys {
            if let value = trimmedNonEmpty(values[key]) {
                return value
            }
        }
        return nil
    }

    private static func normalizeKey(_ rawKey: String) -> String {
        rawKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: ".")
            .replacingOccurrences(of: "\\", with: ".")
            .lowercased()
    }

    private static func stripComment(from line: String) -> String {
        var inDoubleQuotes = false
        var inSingleQuotes = false
        var result = ""
        result.reserveCapacity(line.count)
        var sawNonWhitespace = false
        var previousWasWhitespace = true

        for char in line {
            if char == "\"" && !inSingleQuotes {
                inDoubleQuotes.toggle()
            } else if char == "'" && !inDoubleQuotes {
                inSingleQuotes.toggle()
            } else if (char == "#" || char == ";")
                && !inDoubleQuotes
                && !inSingleQuotes
                && (!sawNonWhitespace || previousWasWhitespace) {
                break
            }
            if !char.isWhitespace {
                sawNonWhitespace = true
                previousWasWhitespace = false
            } else {
                previousWasWhitespace = true
            }
            result.append(char)
        }
        return result
    }

    private static func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func isSerializedQtBlob(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("@Variant(")
            || trimmed.hasPrefix("@ByteArray(")
            || trimmed.hasPrefix("@Invalid(")
    }

    private static func parseBool(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on":
            return true
        case "0", "false", "no", "off":
            return false
        default:
            return nil
        }
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
