//
//  CLIProxyUsageModels.swift
//  boringNotch
//
//  CLIProxyAPI errors, management-key storage and wire/data models used by `CLIProxyUsageService`.
//

import Defaults
import Foundation

enum CLIProxyError: LocalizedError, Sendable {
    case invalidURL
    case insecureTransport(String)
    case missingManagementKey
    case unauthorized
    case httpStatus(Int, String)
    case network(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid CLIProxy URL"
        case .insecureTransport(let host):
            return "Refusing to send the CLIProxy key over http:// to \(host). Use https:// (http:// is only allowed for localhost)."
        case .missingManagementKey:
            return "Missing CLIProxy management key"
        case .unauthorized:
            return "CLIProxy key rejected (401)"
        case .httpStatus(let code, let detail):
            return detail.isEmpty ? "CLIProxy HTTP \(code)" : "CLIProxy HTTP \(code): \(detail)"
        case .network(let detail):
            return detail
        case .invalidResponse(let detail):
            return "Invalid CLIProxy response: \(detail)"
        }
    }
}

// MARK: - Management Key Storage

/// Stores the CLIProxy management key in a `0600` file under
/// `~/Library/Application Support/dieuthyno/cliproxy-key` (same approach as `OmniaKeychain`) so
/// ad-hoc CI builds never trigger Login Keychain password prompts and the key never lives in
/// plaintext `UserDefaults`.
enum CLIProxyKeyStore {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var cached: String?
    }

    private nonisolated static let state = State()

    private nonisolated static var directoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dieuthyno", isDirectory: true)
    }

    private nonisolated static let fileName = "cliproxy-key"

    private nonisolated static var fileURL: URL? {
        directoryURL?.appendingPathComponent(fileName, isDirectory: false)
    }

    /// The saved (trimmed) management key, or `""` when there is none. Migrates a legacy
    /// `UserDefaults` value first, so a key pasted into an older Settings field is picked up.
    nonisolated static func load() -> String {
        state.lock.lock()
        defer { state.lock.unlock() }
        migrateLocked()
        if let cached = state.cached { return cached }
        let value = readFileLocked()
        state.cached = value
        return value
    }

    /// Saves the trimmed key (an empty key deletes the file). Also clears any legacy `UserDefaults` copy.
    @discardableResult
    nonisolated static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete()
            return true
        }
        state.lock.lock()
        defer { state.lock.unlock() }
        guard writeFileLocked(trimmed) else { return false }
        state.cached = trimmed
        clearLegacyDefaults()
        return true
    }

    nonisolated static func delete() {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let url = fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        LegacyStorageMigration.removeLegacyFile(named: fileName)
        state.cached = ""
        clearLegacyDefaults()
    }

    /// Moves a plaintext `Defaults[.cliProxyManagementKey]` into the `0600` file and clears the default.
    nonisolated static func migrateFromDefaultsIfNeeded() {
        state.lock.lock()
        defer { state.lock.unlock() }
        migrateLocked()
    }

    // MARK: Private

    private nonisolated static func clearLegacyDefaults() {
        if !Defaults[.cliProxyManagementKey].isEmpty {
            Defaults[.cliProxyManagementKey] = ""
        }
    }

    private nonisolated static func migrateLocked() {
        let legacy = Defaults[.cliProxyManagementKey].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !legacy.isEmpty else { return }
        if writeFileLocked(legacy) {
            state.cached = legacy
            Defaults[.cliProxyManagementKey] = ""
        }
    }

    private nonisolated static func readFileLocked() -> String {
        if let url = fileURL {
            LegacyStorageMigration.migrateFileIfNeeded(to: url)
        }
        guard let url = fileURL,
              let raw = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func writeFileLocked(_ key: String) -> Bool {
        guard let destURL = fileURL, let data = key.data(using: .utf8) else { return false }
        let fm = FileManager.default
        let dir = destURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return false
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)

        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var dirURL = dir
        try? dirURL.setResourceValues(excluded)

        let tempURL = dir.appendingPathComponent(".cliproxy-key.\(UUID().uuidString).tmp", isDirectory: false)
        guard fm.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: 0o600)]
        ) else {
            return false
        }

        do {
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destURL)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            return false
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destURL.path)
        var fileURLCopy = destURL
        try? fileURLCopy.setResourceValues(excluded)
        return true
    }
}

// MARK: - Service Models

extension CLIProxyUsageService {
    /// Result of one `v0/management/api-call`. `statusCode` is the *upstream* status when the
    /// management call itself succeeded, otherwise the management HTTP status (or nil on transport errors).
    struct ProxyCallOutcome: Sendable {
        let statusCode: Int?
        let body: String?
        /// Sanitized detail (key/Bearer redacted, single line, truncated). Empty on success.
        let detail: String
        /// True when the management API answered and relayed an upstream response.
        let reachedUpstream: Bool

        var isOK: Bool {
            guard reachedUpstream, let statusCode else { return false }
            return (200...299).contains(statusCode)
        }

        /// Auth/rate-limit failures and transport failures: retrying other endpoints only amplifies load.
        var shouldStop: Bool {
            if !reachedUpstream { return true }
            guard let statusCode else { return false }
            return statusCode == 401 || statusCode == 403 || statusCode == 429
        }

        var unavailableMessage: String {
            var base = "Quota unavailable"
            if let statusCode {
                base += " (HTTP \(statusCode)"
                if !detail.isEmpty, detail.count <= 60 { base += ": \(detail)" }
                base += ")"
            } else if !detail.isEmpty, detail.count <= 60 {
                base += " (\(detail))"
            }
            return base
        }
    }

    /// Per-account `loadCodeAssist` project + last working summary endpoint, so polls don't redo
    /// the metadata call or serially probe every endpoint.
    final class AntigravityCache: @unchecked Sendable {
        struct Entry {
            var projectID: String?
            var projectLookedUp: Bool
            var endpoint: String?
            var expires: Date
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]
        private static let positiveTTL: TimeInterval = 30 * 60
        private static let negativeTTL: TimeInterval = 5 * 60

        func entry(for key: String) -> Entry? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key] else { return nil }
            if entry.expires <= Date() {
                entries[key] = nil
                return nil
            }
            return entry
        }

        func storeProject(_ projectID: String?, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            var entry = entries[key] ?? Entry(projectID: nil, projectLookedUp: false, endpoint: nil, expires: .distantPast)
            entry.projectID = projectID
            entry.projectLookedUp = true
            let ttl = projectID == nil ? Self.negativeTTL : Self.positiveTTL
            entry.expires = max(entry.expires, Date().addingTimeInterval(ttl))
            entries[key] = entry
        }

        func storeEndpoint(_ endpoint: String, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            var entry = entries[key] ?? Entry(projectID: nil, projectLookedUp: false, endpoint: nil, expires: .distantPast)
            entry.endpoint = endpoint
            entry.expires = Date().addingTimeInterval(Self.positiveTTL)
            entries[key] = entry
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            entries.removeAll()
        }
    }

    nonisolated static let antigravityCache = AntigravityCache()

    /// Keeps the highest-utilization (tightest) window per slot when several buckets map to it.
    struct AntigravityWindowAccumulator {
        var fiveHour: AIUsageWindow?
        var weekly: AIUsageWindow?

        private static func tighter(_ existing: AIUsageWindow?, _ new: AIUsageWindow) -> AIUsageWindow {
            guard let existing else { return new }
            return new.clampedUsedPercent > existing.clampedUsedPercent ? new : existing
        }

        mutating func absorb(_ window: AIUsageWindow, isFiveHour: Bool) {
            if isFiveHour {
                fiveHour = Self.tighter(fiveHour, window)
            } else {
                weekly = Self.tighter(weekly, window)
            }
        }

        var hasAny: Bool { fiveHour != nil || weekly != nil }
    }

    // MARK: - Wire DTOs

    struct AuthFilesResponse: Decodable, Sendable {
        let files: [AuthFileEntry]?
    }

    /// `id_token` is an object on Codex auth files and may be a plain string elsewhere.
    struct AuthIDToken: Decodable, Sendable {
        let chatgptAccountId: String?
        let planType: String?

        enum CodingKeys: String, CodingKey {
            case chatgptAccountId = "chatgpt_account_id"
            case planType = "plan_type"
        }

        init(from decoder: Decoder) throws {
            if let c = try? decoder.container(keyedBy: CodingKeys.self) {
                chatgptAccountId = try? c.decode(String.self, forKey: .chatgptAccountId)
                planType = try? c.decode(String.self, forKey: .planType)
            } else {
                chatgptAccountId = nil
                planType = nil
            }
        }
    }

    struct AuthFileEntry: Decodable, Sendable {
        let id: String?
        let name: String?
        let provider: String?
        let type: String?
        let email: String?
        let account: String?
        let label: String?
        let authIndex: String?
        let projectId: String?
        let status: String?
        let statusMessage: String?
        let disabled: Bool?
        let unavailable: Bool?
        let modelQuotas: [String: ModelQuotaEntry]?
        let idToken: AuthIDToken?

        enum CodingKeys: String, CodingKey {
            case id, name, provider, type, email, account, label, status, disabled, unavailable
            case authIndex = "auth_index"
            case projectId = "project_id"
            case statusMessage = "status_message"
            case modelQuotas = "model_quotas"
            case idToken = "id_token"
        }

        var normalizedProvider: String {
            (provider ?? type ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }

        /// Provider name safe to embed in an item id.
        var providerSlug: String {
            let mapped = normalizedProvider.map { ch -> Character in
                (ch.isLetter || ch.isNumber || ch == "-") ? ch : "-"
            }
            let slug = String(mapped)
            return slug.isEmpty ? "unknown" : slug
        }

        /// Stable per-file key: auth filename, else id, else auth index.
        var fileKey: String {
            for candidate in [name, id, authIndex] {
                if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    return value
                }
            }
            return "unknown"
        }

        var resolvedEmail: String? {
            for candidate in [email, account, label, name] {
                if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    return value
                }
            }
            return nil
        }
    }

    struct ModelQuotaEntry: Decodable, Sendable {
        let observedAt: String?
        let signals: [String: String]?

        enum CodingKeys: String, CodingKey {
            case observedAt = "observed_at"
            case signals
        }
    }

    struct ProxyAPICallRequest: Encodable, Sendable {
        let authIndex: String
        let method: String
        let url: String
        let header: [String: String]
        let data: String?
    }

    struct ProxyAPICallResponse: Decodable, Sendable {
        let statusCode: Int?
        let body: String?

        enum CodingKeys: String, CodingKey {
            case statusCode = "status_code"
            case body
        }
    }

    struct ClaudeOAuthUsageResponse: Decodable, Sendable {
        let fiveHour: ClaudeRateBucket?
        let sevenDay: ClaudeRateBucket?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    struct ClaudeRateBucket: Decodable, Sendable {
        let utilization: Double?
        let resetsAt: String?

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            utilization = c.flexibleDouble(.utilization)
            resetsAt = try? c.decode(String.self, forKey: .resetsAt)
        }
    }

    struct CodexUsageResponse: Decodable, Sendable {
        let planType: String?
        let rateLimit: CodexRateLimit?

        enum CodingKeys: String, CodingKey {
            case planType = "plan_type"
            case rateLimit = "rate_limit"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            planType = try? c.decode(String.self, forKey: .planType)
            rateLimit = try? c.decode(CodexRateLimit.self, forKey: .rateLimit)
        }
    }

    struct CodexRateLimit: Decodable, Sendable {
        let primaryWindow: CodexWindow?
        let secondaryWindow: CodexWindow?

        enum CodingKeys: String, CodingKey {
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            primaryWindow = try? c.decode(CodexWindow.self, forKey: .primaryWindow)
            secondaryWindow = try? c.decode(CodexWindow.self, forKey: .secondaryWindow)
        }
    }

    struct CodexWindow: Decodable, Sendable {
        let usedPercent: Double?
        let limitWindowSeconds: Double?
        let resetAfterSeconds: Double?
        let resetAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case limitWindowSeconds = "limit_window_seconds"
            case resetAfterSeconds = "reset_after_seconds"
            case resetAt = "reset_at"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            usedPercent = c.flexibleDouble(.usedPercent)
            limitWindowSeconds = c.flexibleDouble(.limitWindowSeconds)
            resetAfterSeconds = c.flexibleDouble(.resetAfterSeconds)
            resetAt = c.flexibleDouble(.resetAt)
        }

        func toWindow() -> AIUsageWindow? {
            guard let usedPercent else { return nil }
            let minutes = limitWindowSeconds.map { Int(($0 / 60).rounded()) }
            let reset: Date?
            if let resetAt, resetAt > 0 {
                reset = Date(timeIntervalSince1970: resetAt)
            } else if let resetAfterSeconds, resetAfterSeconds > 0 {
                reset = Date().addingTimeInterval(resetAfterSeconds)
            } else {
                reset = nil
            }
            return AIUsageWindow(
                usedPercent: usedPercent,
                windowMinutes: minutes,
                resetsAt: reset,
                resetDescription: nil
            )
        }
    }

    struct GeminiCLIQuotaResponse: Decodable, Sendable {
        let buckets: [GeminiCLIQuotaBucket]?

        enum CodingKeys: String, CodingKey { case buckets }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            buckets = try? c.decode([GeminiCLIQuotaBucket].self, forKey: .buckets)
        }
    }

    struct GeminiCLIQuotaBucket: Decodable, Sendable {
        let remainingFraction: Double?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case remainingFraction
            case resetTime
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            remainingFraction = c.flexibleDouble(.remainingFraction)
            resetTime = try? c.decode(String.self, forKey: .resetTime)
        }
    }

    struct AntigravityLoadCodeAssistResponse: Decodable, Sendable {
        let cloudaicompanionProject: String?
    }

    struct AntigravityQuotaSummaryResponse: Decodable, Sendable {
        let groups: [AntigravityQuotaGroup]?
    }

    struct AntigravityQuotaGroup: Decodable, Sendable {
        let displayName: String?
        let description: String?
        let buckets: [AntigravityQuotaBucket]?
    }

    struct AntigravityQuotaBucket: Decodable, Sendable {
        let bucketId: String?
        let displayName: String?
        let window: String?
        let resetTime: String?
        let remainingFraction: Double?

        enum CodingKeys: String, CodingKey {
            case bucketId
            case displayName
            case window
            case resetTime
            case remainingFraction
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bucketId = try? c.decode(String.self, forKey: .bucketId)
            displayName = try? c.decode(String.self, forKey: .displayName)
            window = try? c.decode(String.self, forKey: .window)
            resetTime = try? c.decode(String.self, forKey: .resetTime)
            remainingFraction = c.flexibleDouble(.remainingFraction)
        }
    }

    struct AntigravityModelsResponse: Decodable, Sendable {
        let models: [String: AntigravityModelInfo]?
    }

    struct AntigravityModelInfo: Decodable, Sendable {
        let quotaInfo: AntigravityQuotaInfo?
        let modelProvider: String?
    }

    struct AntigravityQuotaInfo: Decodable, Sendable {
        let remainingFraction: Double?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case remainingFraction
            case resetTime
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            remainingFraction = c.flexibleDouble(.remainingFraction)
            resetTime = try? c.decode(String.self, forKey: .resetTime)
        }
    }
}

// MARK: - Decoding Helpers

private extension KeyedDecodingContainer {
    /// Decodes a number that may arrive as Double, Int or numeric String; nil if absent/other.
    func flexibleDouble(_ key: Key) -> Double? {
        if let d = try? decode(Double.self, forKey: key) { return d }
        if let i = try? decode(Int.self, forKey: key) { return Double(i) }
        if let s = try? decode(String.self, forKey: key) { return Double(s) }
        return nil
    }
}
