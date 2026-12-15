//
//  CLIProxyUsageService.swift
//  boringNotch
//
//  Native CLIProxyAPI management client for AI Usage (Claude, Antigravity, Codex, Gemini CLI
//  and status-only rows for every other provider CLIProxy has auth files for).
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
/// `~/Library/Application Support/orvios/cliproxy-key` (same approach as `OmniaKeychain`) so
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
            .appendingPathComponent("orvios", isDirectory: true)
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

// MARK: - Usage Service

enum CLIProxyUsageService {
    /// Never follows redirects: a redirect must not carry the management Bearer token elsewhere.
    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    /// Drops cached Antigravity project/endpoint metadata (call when settings affecting it change).
    nonisolated static func invalidateCaches() {
        antigravityCache.clear()
    }

    nonisolated static func isLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    nonisolated static func fetchUsage(
        baseURL rawBaseURL: String,
        managementKey rawKey: String
    ) async -> Result<[AIProviderUsage], CLIProxyError> {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(.missingManagementKey) }

        let trimmedBase = rawBaseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty,
              let baseURL = URL(string: trimmedBase),
              let scheme = baseURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = baseURL.host, !host.isEmpty else {
            return .failure(.invalidURL)
        }

        // The management key is a Bearer token: only allow cleartext http:// for loopback hosts.
        if scheme == "http" && !isLoopbackHost(host) {
            return .failure(.insecureTransport(host))
        }

        let authFilesResult = await fetchAuthFiles(baseURL: baseURL, managementKey: key)
        let files: [AuthFileEntry]
        switch authFilesResult {
        case .success(let list):
            files = list
        case .failure(let error):
            return .failure(error)
        }

        let activeFiles = files.filter { file in
            guard file.disabled != true,
                  file.status?.lowercased() != "error",
                  let authIndex = file.authIndex, !authIndex.isEmpty else {
                return false
            }
            return !file.normalizedProvider.isEmpty
        }

        if activeFiles.isEmpty {
            return .success([])
        }

        let jobs = assignUniqueIDs(to: activeFiles)

        let items = await withTaskGroup(of: AIProviderUsage?.self, returning: [AIProviderUsage].self) { group in
            for job in jobs {
                group.addTask {
                    switch job.file.normalizedProvider {
                    case "claude":
                        return await fetchClaudeUsage(file: job.file, itemID: job.id, baseURL: baseURL, managementKey: key)
                    case "antigravity":
                        return await fetchAntigravityUsage(file: job.file, itemID: job.id, baseURL: baseURL, managementKey: key)
                    case "codex":
                        return await fetchCodexUsage(file: job.file, itemID: job.id, baseURL: baseURL, managementKey: key)
                    case "gemini", "gemini-cli", "geminicli", "gemini_cli":
                        return await fetchGeminiCLIUsage(file: job.file, itemID: job.id, baseURL: baseURL, managementKey: key)
                    default:
                        return statusOnlyItem(file: job.file, itemID: job.id)
                    }
                }
            }

            var collected: [AIProviderUsage] = []
            for await item in group {
                if let item {
                    collected.append(item)
                }
            }
            return collected
        }

        let sorted = items.sorted { lhs, rhs in
            if lhs.kind.sortOrder != rhs.kind.sortOrder {
                return lhs.kind.sortOrder < rhs.kind.sortOrder
            }
            let lKey = (lhs.accountEmail ?? lhs.id).lowercased()
            let rKey = (rhs.accountEmail ?? rhs.id).lowercased()
            if lKey != rKey {
                return lKey < rKey
            }
            return lhs.id < rhs.id
        }

        return .success(sorted)
    }

    /// Builds deterministic, globally unique item ids. The legacy `cliproxy-<provider>-<email|authIndex>`
    /// form is kept (so pinned-provider settings keep working) unless two auth files collide, in which
    /// case the auth file key is appended.
    private nonisolated static func assignUniqueIDs(
        to files: [AuthFileEntry]
    ) -> [(file: AuthFileEntry, id: String)] {
        let ordered = files.sorted { $0.fileKey.lowercased() < $1.fileKey.lowercased() }
        let bases = ordered.map { file -> String in
            let identity = (file.resolvedEmail ?? file.authIndex ?? file.fileKey).lowercased()
            return "cliproxy-\(file.providerSlug)-\(identity)"
        }
        var baseCounts: [String: Int] = [:]
        for base in bases { baseCounts[base, default: 0] += 1 }

        var seen = Set<String>()
        var result: [(file: AuthFileEntry, id: String)] = []
        for (file, base) in zip(ordered, bases) {
            var id = (baseCounts[base] ?? 0) > 1 ? "\(base)-\(file.fileKey.lowercased())" : base
            if seen.contains(id) {
                var n = 2
                while seen.contains("\(id)-\(n)") { n += 1 }
                id = "\(id)-\(n)"
            }
            seen.insert(id)
            result.append((file, id))
        }
        return result
    }

    // MARK: - Sanitizing

    /// Single-line, key-free, length-limited text that is safe to show in UI and logs.
    private nonisolated static func sanitize(_ text: String, key: String, limit: Int = 120) -> String {
        var out = text
        if !key.isEmpty {
            out = out.replacingOccurrences(of: key, with: "***")
        }
        out = out.replacingOccurrences(
            of: #"(?i)bearer\s+[A-Za-z0-9._~+/=\-]+"#,
            with: "Bearer ***",
            options: .regularExpression
        )
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(out.prefix(limit))
    }

    // MARK: - Auth Files

    private nonisolated static func fetchAuthFiles(
        baseURL: URL,
        managementKey: String
    ) async -> Result<[AuthFileEntry], CLIProxyError> {
        let url = baseURL.appendingPathComponent("v0/management/auth-files")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.invalidResponse("No HTTP response"))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .failure(.unauthorized)
            }
            guard (200...299).contains(http.statusCode) else {
                let bodyText = sanitize(String(data: data, encoding: .utf8) ?? "", key: managementKey)
                return .failure(.httpStatus(http.statusCode, bodyText))
            }

            let decoded = try JSONDecoder().decode(AuthFilesResponse.self, from: data)
            return .success(decoded.files ?? [])
        } catch let error as CLIProxyError {
            return .failure(error)
        } catch let error as DecodingError {
            return .failure(.invalidResponse(sanitize(error.localizedDescription, key: managementKey)))
        } catch {
            return .failure(.network(sanitize(error.localizedDescription, key: managementKey)))
        }
    }

    // MARK: - Management Proxy API Call

    /// Result of one `v0/management/api-call`. `statusCode` is the *upstream* status when the
    /// management call itself succeeded, otherwise the management HTTP status (or nil on transport errors).
    private struct ProxyCallOutcome: Sendable {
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

    private nonisolated static func proxyAPICall(
        baseURL: URL,
        managementKey: String,
        payload: ProxyAPICallRequest
    ) async -> ProxyCallOutcome {
        let url = baseURL.appendingPathComponent("v0/management/api-call")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return ProxyCallOutcome(statusCode: nil, body: nil, detail: "No HTTP response", reachedUpstream: false)
            }
            guard (200...299).contains(http.statusCode) else {
                let text = sanitize(String(data: data, encoding: .utf8) ?? "", key: managementKey)
                return ProxyCallOutcome(statusCode: http.statusCode, body: nil, detail: text, reachedUpstream: false)
            }
            let decoded = try JSONDecoder().decode(ProxyAPICallResponse.self, from: data)
            let upstream = decoded.statusCode
            let ok = upstream.map { (200...299).contains($0) } ?? false
            let detail = ok ? "" : sanitize(decoded.body ?? "", key: managementKey)
            return ProxyCallOutcome(statusCode: upstream, body: decoded.body, detail: detail, reachedUpstream: true)
        } catch {
            return ProxyCallOutcome(
                statusCode: nil,
                body: nil,
                detail: sanitize(error.localizedDescription, key: managementKey),
                reachedUpstream: false
            )
        }
    }

    private nonisolated static func decodeBody<T: Decodable>(_ type: T.Type, from outcome: ProxyCallOutcome) -> T? {
        guard outcome.isOK, let data = outcome.body?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: - Claude Usage (5h + 7d Weekly)

    private nonisolated static func fetchClaudeUsage(
        file: AuthFileEntry,
        itemID: String,
        baseURL: URL,
        managementKey: String
    ) async -> AIProviderUsage? {
        guard let authIndex = file.authIndex else { return nil }
        let accountEmail = file.resolvedEmail

        let proxyPayload = ProxyAPICallRequest(
            authIndex: authIndex,
            method: "GET",
            url: "https://api.anthropic.com/api/oauth/usage",
            header: [
                "Authorization": "Bearer $TOKEN$",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-code/2.0.32"
            ],
            data: nil
        )

        var fiveHour: AIUsageWindow?
        var sevenDay: AIUsageWindow?

        let outcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: proxyPayload)
        if let usage = decodeBody(ClaudeOAuthUsageResponse.self, from: outcome) {
            if let w5 = usage.fiveHour, let pct = w5.utilization {
                fiveHour = AIUsageWindow(
                    usedPercent: pct,
                    windowMinutes: 300,
                    resetsAt: w5.resetsAt.flatMap { AIUsageWindow.parseISO8601($0) },
                    resetDescription: nil,
                    customTag: "5h"
                )
            }
            if let w7 = usage.sevenDay, let pct = w7.utilization {
                sevenDay = AIUsageWindow(
                    usedPercent: pct,
                    windowMinutes: 10080,
                    resetsAt: w7.resetsAt.flatMap { AIUsageWindow.parseISO8601($0) },
                    resetDescription: nil,
                    customTag: "7d"
                )
            }
        }

        // Fallback to cached rate-limit signals on auth-files if live oauth/usage failed
        if fiveHour == nil && sevenDay == nil {
            let fallback = parseClaudeFallbackSignals(from: file.modelQuotas)
            fiveHour = fallback.fiveHour
            sevenDay = fallback.sevenDay
        }

        guard fiveHour != nil || sevenDay != nil else {
            return AIProviderUsage(
                id: itemID,
                kind: .claude,
                primary: nil,
                secondary: nil,
                tertiary: nil,
                cost: nil,
                planLabel: nil,
                accountEmail: accountEmail,
                errorMessage: outcome.isOK ? "Quota unavailable" : outcome.unavailableMessage,
                source: "cliproxy"
            )
        }

        return AIProviderUsage(
            id: itemID,
            kind: .claude,
            primary: fiveHour,
            secondary: sevenDay,
            tertiary: nil,
            cost: nil,
            planLabel: nil,
            accountEmail: accountEmail,
            errorMessage: nil,
            source: "cliproxy"
        )
    }

    private nonisolated static func parseClaudeFallbackSignals(
        from modelQuotas: [String: ModelQuotaEntry]?
    ) -> (fiveHour: AIUsageWindow?, sevenDay: AIUsageWindow?) {
        guard let modelQuotas, !modelQuotas.isEmpty else { return (nil, nil) }

        let latestSignals = modelQuotas.values
            .sorted { lhs, rhs in
                let lDate = lhs.observedAt.flatMap { AIUsageWindow.parseISO8601($0) } ?? .distantPast
                let rDate = rhs.observedAt.flatMap { AIUsageWindow.parseISO8601($0) } ?? .distantPast
                return lDate > rDate
            }
            .compactMap(\.signals)
            .first { signals in
                signals["Anthropic-Ratelimit-Unified-5h-Utilization"] != nil
                    || signals["Anthropic-Ratelimit-Unified-7d-Utilization"] != nil
            }

        guard let signals = latestSignals else { return (nil, nil) }

        func parseWindow(prefix: String, minutes: Int, tag: String) -> AIUsageWindow? {
            guard let utilStr = signals["Anthropic-Ratelimit-Unified-\(prefix)-Utilization"],
                  let fraction = Double(utilStr) else {
                return nil
            }
            let resetDate: Date? = signals["Anthropic-Ratelimit-Unified-\(prefix)-Reset"]
                .flatMap { Double($0) }
                .map { Date(timeIntervalSince1970: $0) }
            let percent = fraction <= 1.0 ? fraction * 100.0 : fraction
            return AIUsageWindow(
                usedPercent: percent,
                windowMinutes: minutes,
                resetsAt: resetDate,
                resetDescription: nil,
                customTag: tag
            )
        }

        return (
            parseWindow(prefix: "5h", minutes: 300, tag: "5h"),
            parseWindow(prefix: "7d", minutes: 10080, tag: "7d")
        )
    }

    // MARK: - Antigravity Usage (Gemini 5H + Weekly)

    private nonisolated static let antigravityQuotaSummaryEndpoints = [
        "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
        "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:retrieveUserQuotaSummary",
        "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    ]

    /// Per-account `loadCodeAssist` project + last working summary endpoint, so polls don't redo
    /// the metadata call or serially probe every endpoint.
    private final class AntigravityCache: @unchecked Sendable {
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

    private nonisolated static let antigravityCache = AntigravityCache()

    /// Keeps the highest-utilization (tightest) window per slot when several buckets map to it.
    private struct AntigravityWindowAccumulator {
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

    private nonisolated static func isGeminiGroup(_ group: AntigravityQuotaGroup) -> Bool {
        let name = (group.displayName ?? "").lowercased()
        if name.contains("gemini") { return true }
        return (group.buckets ?? []).contains { ($0.bucketId ?? "").lowercased().hasPrefix("gemini") }
    }

    private nonisolated static func isFiveHourBucket(window: String, bucket: String, display: String) -> Bool {
        window == "5h"
            || window == "five-hour"
            || window == "five_hour"
            || window == "5-hour"
            || bucket.contains("5h")
            || display.contains("five hour")
            || display.contains("5 hour")
            || display.contains("5-hour")
    }

    private nonisolated static func isWeeklyBucket(window: String, bucket: String, display: String) -> Bool {
        let windowMatches = ["weekly", "week", "7d", "7-day", "7 day", "seven-day", "seven_day"].contains(window)
        return windowMatches
            || bucket.contains("weekly")
            || bucket.contains("7d")
            || display.contains("weekly")
            || display.contains("7d")
            || display.contains("7-day")
            || display.contains("7 day")
    }

    private nonisolated static func fetchAntigravityUsage(
        file: AuthFileEntry,
        itemID: String,
        baseURL: URL,
        managementKey: String
    ) async -> AIProviderUsage? {
        guard let authIndex = file.authIndex else { return nil }
        let accountEmail = file.resolvedEmail
        let allModels = Defaults[.aiUsageAntigravityAllModels]
        let cacheKey = "\(baseURL.absoluteString)|\(authIndex)"
        let cached = antigravityCache.entry(for: cacheKey)

        func errorItem(_ message: String) -> AIProviderUsage {
            AIProviderUsage(
                id: itemID,
                kind: .antigravity,
                primary: nil,
                secondary: nil,
                tertiary: nil,
                cost: nil,
                planLabel: nil,
                accountEmail: accountEmail,
                errorMessage: message,
                source: "cliproxy"
            )
        }

        let summaryHeaders: [String: String] = [
            "Authorization": "Bearer $TOKEN$",
            "Content-Type": "application/json",
            "User-Agent": "antigravity/hub/2.23.0 darwin/arm64"
        ]

        var projectID = file.projectId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if projectID?.isEmpty == true { projectID = nil }
        if projectID == nil { projectID = cached?.projectID }

        if projectID == nil && !(cached?.projectLookedUp ?? false) {
            let loadPayload = ProxyAPICallRequest(
                authIndex: authIndex,
                method: "POST",
                url: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
                header: summaryHeaders,
                data: "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}"
            )
            let loadOutcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: loadPayload)
            if let loadDecoded = decodeBody(AntigravityLoadCodeAssistResponse.self, from: loadOutcome),
               let resolved = loadDecoded.cloudaicompanionProject?.trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty {
                projectID = resolved
                antigravityCache.storeProject(resolved, for: cacheKey)
            } else if loadOutcome.shouldStop {
                // Auth / rate limit / transport failure: stop now instead of amplifying with more calls.
                return errorItem(loadOutcome.unavailableMessage)
            } else {
                antigravityCache.storeProject(nil, for: cacheKey)
            }
        }

        let summaryBody: String
        if let projectID, !projectID.isEmpty,
           let encoded = try? JSONSerialization.data(withJSONObject: ["project": projectID]),
           let json = String(data: encoded, encoding: .utf8) {
            summaryBody = json
        } else {
            summaryBody = "{}"
        }

        var accumulator = AntigravityWindowAccumulator()
        var gotSummaryResponse = false
        var stopOutcome: ProxyCallOutcome?

        var endpoints = antigravityQuotaSummaryEndpoints
        if let preferred = cached?.endpoint, let idx = endpoints.firstIndex(of: preferred), idx != 0 {
            endpoints.remove(at: idx)
            endpoints.insert(preferred, at: 0)
        }

        for endpoint in endpoints {
            let proxyPayload = ProxyAPICallRequest(
                authIndex: authIndex,
                method: "POST",
                url: endpoint,
                header: summaryHeaders,
                data: summaryBody
            )

            let outcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: proxyPayload)
            if outcome.shouldStop {
                stopOutcome = outcome
                break
            }
            guard let decoded = decodeBody(AntigravityQuotaSummaryResponse.self, from: outcome),
                  let groups = decoded.groups, !groups.isEmpty else {
                continue
            }

            gotSummaryResponse = true

            // Default: Gemini groups only (intentionally skip Claude/GPT 3p quota bars).
            // Opt-in `aiUsageAntigravityAllModels` also aggregates the other groups.
            let selectedGroups = allModels ? groups : groups.filter(isGeminiGroup)

            for group in selectedGroups {
                for bucket in group.buckets ?? [] {
                    let resetDate = bucket.resetTime.flatMap { str -> Date? in
                        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? nil : AIUsageWindow.parseISO8601(trimmed)
                    }
                    // Google proto3 JSON omits remainingFraction when 0.0 (100% used) and may omit resetTime when untouched.
                    guard bucket.remainingFraction != nil || resetDate != nil else { continue }
                    let remaining = min(max(bucket.remainingFraction ?? 0.0, 0.0), 1.0)
                    let usedPercent = min(max((1.0 - remaining) * 100.0, 0), 100)

                    let windowKey = (bucket.window ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let bucketKey = (bucket.bucketId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let displayKey = (bucket.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                    if isFiveHourBucket(window: windowKey, bucket: bucketKey, display: displayKey) {
                        accumulator.absorb(
                            AIUsageWindow(
                                usedPercent: usedPercent,
                                windowMinutes: 300,
                                resetsAt: resetDate,
                                resetDescription: nil,
                                customTag: "5h"
                            ),
                            isFiveHour: true
                        )
                    } else if isWeeklyBucket(window: windowKey, bucket: bucketKey, display: displayKey) {
                        accumulator.absorb(
                            AIUsageWindow(
                                usedPercent: usedPercent,
                                windowMinutes: 10080,
                                resetsAt: resetDate,
                                resetDescription: nil,
                                customTag: "7d"
                            ),
                            isFiveHour: false
                        )
                    }
                }
            }

            if accumulator.hasAny {
                antigravityCache.storeEndpoint(endpoint, for: cacheKey)
                break
            }
        }

        // Fallback to fetchAvailableModels if retrieveUserQuotaSummary failed (and we were not told to back off)
        if !gotSummaryResponse && stopOutcome == nil {
            let fallbackPayload = ProxyAPICallRequest(
                authIndex: authIndex,
                method: "POST",
                url: "https://daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels",
                header: [
                    "Authorization": "Bearer $TOKEN$",
                    "Content-Type": "application/json",
                    "User-Agent": "antigravity/1.11.5 darwin/arm64"
                ],
                data: "{}"
            )

            let outcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: fallbackPayload)
            if outcome.shouldStop {
                stopOutcome = outcome
            } else if let decoded = decodeBody(AntigravityModelsResponse.self, from: outcome),
                      let models = decoded.models {
                var worst: (remaining: Double, resetAt: Date?)?
                for (modelName, entry) in models {
                    let lower = modelName.lowercased()
                    if lower.hasPrefix("tab_") { continue }
                    let isGemini = lower.hasPrefix("gemini") || entry.modelProvider == "MODEL_PROVIDER_GOOGLE"
                    guard isGemini || allModels, let qi = entry.quotaInfo else { continue }

                    let resetDate = qi.resetTime.flatMap { str -> Date? in
                        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? nil : AIUsageWindow.parseISO8601(trimmed)
                    }
                    guard qi.remainingFraction != nil || resetDate != nil else { continue }
                    let remaining = min(max(qi.remainingFraction ?? 0.0, 0.0), 1.0)
                    if let existing = worst {
                        if remaining < existing.remaining || (remaining == existing.remaining && existing.resetAt == nil && resetDate != nil) {
                            worst = (remaining, resetDate)
                        }
                    } else {
                        worst = (remaining, resetDate)
                    }
                }

                if let pool = worst {
                    let usedPercent = min(max((1.0 - pool.remaining) * 100.0, 0), 100)
                    let isWeekly = pool.resetAt.map { $0.timeIntervalSinceNow > 12 * 3600 } ?? false
                    let window = AIUsageWindow(
                        usedPercent: usedPercent,
                        windowMinutes: isWeekly ? 10080 : 300,
                        resetsAt: pool.resetAt,
                        resetDescription: nil,
                        customTag: isWeekly ? "7d" : "5h"
                    )
                    accumulator.absorb(window, isFiveHour: !isWeekly)
                }
            }
        }

        let primary = accumulator.fiveHour ?? accumulator.weekly
        let secondary = accumulator.fiveHour != nil ? accumulator.weekly : nil

        let message: String?
        if primary != nil {
            message = nil
        } else if let stopOutcome {
            message = stopOutcome.unavailableMessage
        } else {
            message = gotSummaryResponse ? "No quota buckets" : "Quota unavailable"
        }

        return AIProviderUsage(
            id: itemID,
            kind: .antigravity,
            primary: primary,
            secondary: secondary,
            tertiary: nil,
            cost: nil,
            planLabel: nil,
            accountEmail: accountEmail,
            errorMessage: message,
            source: "cliproxy"
        )
    }

    // MARK: - Codex / OpenAI (ChatGPT usage)

    private nonisolated static func fetchCodexUsage(
        file: AuthFileEntry,
        itemID: String,
        baseURL: URL,
        managementKey: String
    ) async -> AIProviderUsage? {
        guard let authIndex = file.authIndex else { return nil }
        let accountEmail = file.resolvedEmail

        var headers: [String: String] = [
            "Authorization": "Bearer $TOKEN$",
            "Content-Type": "application/json",
            "User-Agent": "codex_cli_rs/0.76.0 (Debian 13.0.0; x86_64) WindowsTerminal"
        ]
        if let accountID = file.idToken?.chatgptAccountId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !accountID.isEmpty {
            headers["Chatgpt-Account-Id"] = accountID
        }

        let payload = ProxyAPICallRequest(
            authIndex: authIndex,
            method: "GET",
            url: "https://chatgpt.com/backend-api/wham/usage",
            header: headers,
            data: nil
        )
        let outcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: payload)
        let plan = file.idToken?.planType

        guard let decoded = decodeBody(CodexUsageResponse.self, from: outcome) else {
            return AIProviderUsage(
                id: itemID,
                kind: .codex,
                primary: nil,
                secondary: nil,
                tertiary: nil,
                cost: nil,
                planLabel: plan,
                accountEmail: accountEmail,
                errorMessage: outcome.isOK ? "Quota unavailable" : outcome.unavailableMessage,
                source: "cliproxy"
            )
        }

        let primary = decoded.rateLimit?.primaryWindow?.toWindow()
        let secondary = decoded.rateLimit?.secondaryWindow?.toWindow()

        return AIProviderUsage(
            id: itemID,
            kind: .codex,
            primary: primary,
            secondary: secondary,
            tertiary: nil,
            cost: nil,
            planLabel: decoded.planType ?? plan,
            accountEmail: accountEmail,
            errorMessage: (primary == nil && secondary == nil) ? "No quota windows" : nil,
            source: "cliproxy"
        )
    }

    // MARK: - Gemini CLI (daily quota buckets)

    private nonisolated static func fetchGeminiCLIUsage(
        file: AuthFileEntry,
        itemID: String,
        baseURL: URL,
        managementKey: String
    ) async -> AIProviderUsage? {
        guard let authIndex = file.authIndex else { return nil }
        let accountEmail = file.resolvedEmail

        let project = file.projectId?
            .split(separator: ",")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !project.isEmpty,
              let bodyData = try? JSONSerialization.data(withJSONObject: ["project": project]),
              let body = String(data: bodyData, encoding: .utf8) else {
            return statusOnlyItem(file: file, itemID: itemID, note: "Account active · no project id")
        }

        let payload = ProxyAPICallRequest(
            authIndex: authIndex,
            method: "POST",
            url: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota",
            header: [
                "Authorization": "Bearer $TOKEN$",
                "Content-Type": "application/json"
            ],
            data: body
        )
        let outcome = await proxyAPICall(baseURL: baseURL, managementKey: managementKey, payload: payload)

        guard let decoded = decodeBody(GeminiCLIQuotaResponse.self, from: outcome) else {
            return AIProviderUsage(
                id: itemID,
                kind: .gemini,
                primary: nil,
                secondary: nil,
                tertiary: nil,
                cost: nil,
                planLabel: nil,
                accountEmail: accountEmail,
                errorMessage: outcome.isOK ? "Quota unavailable" : outcome.unavailableMessage,
                source: "cliproxy"
            )
        }

        // Tightest bucket across models.
        var worst: (remaining: Double, resetAt: Date?)?
        for bucket in decoded.buckets ?? [] {
            let resetDate = bucket.resetTime.flatMap { AIUsageWindow.parseISO8601($0) }
            guard bucket.remainingFraction != nil || resetDate != nil else { continue }
            let remaining = min(max(bucket.remainingFraction ?? 0.0, 0.0), 1.0)
            if worst == nil || remaining < worst!.remaining {
                worst = (remaining, resetDate)
            }
        }

        guard let pool = worst else {
            return statusOnlyItem(file: file, itemID: itemID, note: "Account active · no quota buckets")
        }

        let window = AIUsageWindow(
            usedPercent: min(max((1.0 - pool.remaining) * 100.0, 0), 100),
            windowMinutes: 1440,
            resetsAt: pool.resetAt,
            resetDescription: nil,
            customTag: "1d"
        )
        return AIProviderUsage(
            id: itemID,
            kind: .gemini,
            primary: window,
            secondary: nil,
            tertiary: nil,
            cost: nil,
            planLabel: nil,
            accountEmail: accountEmail,
            errorMessage: nil,
            source: "cliproxy"
        )
    }

    // MARK: - Status-Only Providers

    /// Row for providers CLIProxy has an account for but whose quota we can't read (Copilot, Qwen, Kimi, …).
    private nonisolated static func statusOnlyItem(
        file: AuthFileEntry,
        itemID: String,
        note: String? = nil
    ) -> AIProviderUsage {
        let resolvedNote = note
            ?? (file.unavailable == true ? "Temporarily unavailable" : "Account active · no quota data")
        return AIProviderUsage(
            id: itemID,
            kind: AIProviderKind(rawID: file.normalizedProvider),
            primary: nil,
            secondary: nil,
            tertiary: nil,
            cost: nil,
            planLabel: file.idToken?.planType,
            accountEmail: file.resolvedEmail,
            errorMessage: nil,
            source: "cliproxy",
            statusNote: resolvedNote
        )
    }

    // MARK: - Wire DTOs

    private struct AuthFilesResponse: Decodable, Sendable {
        let files: [AuthFileEntry]?
    }

    /// `id_token` is an object on Codex auth files and may be a plain string elsewhere.
    private struct AuthIDToken: Decodable, Sendable {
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

    private struct AuthFileEntry: Decodable, Sendable {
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

    private struct ModelQuotaEntry: Decodable, Sendable {
        let observedAt: String?
        let signals: [String: String]?

        enum CodingKeys: String, CodingKey {
            case observedAt = "observed_at"
            case signals
        }
    }

    private struct ProxyAPICallRequest: Encodable, Sendable {
        let authIndex: String
        let method: String
        let url: String
        let header: [String: String]
        let data: String?
    }

    private struct ProxyAPICallResponse: Decodable, Sendable {
        let statusCode: Int?
        let body: String?

        enum CodingKeys: String, CodingKey {
            case statusCode = "status_code"
            case body
        }
    }

    private struct ClaudeOAuthUsageResponse: Decodable, Sendable {
        let fiveHour: ClaudeRateBucket?
        let sevenDay: ClaudeRateBucket?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    private struct ClaudeRateBucket: Decodable, Sendable {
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

    private struct CodexUsageResponse: Decodable, Sendable {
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

    private struct CodexRateLimit: Decodable, Sendable {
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

    private struct CodexWindow: Decodable, Sendable {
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

    private struct GeminiCLIQuotaResponse: Decodable, Sendable {
        let buckets: [GeminiCLIQuotaBucket]?

        enum CodingKeys: String, CodingKey { case buckets }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            buckets = try? c.decode([GeminiCLIQuotaBucket].self, forKey: .buckets)
        }
    }

    private struct GeminiCLIQuotaBucket: Decodable, Sendable {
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

    private struct AntigravityLoadCodeAssistResponse: Decodable, Sendable {
        let cloudaicompanionProject: String?
    }

    private struct AntigravityQuotaSummaryResponse: Decodable, Sendable {
        let groups: [AntigravityQuotaGroup]?
    }

    private struct AntigravityQuotaGroup: Decodable, Sendable {
        let displayName: String?
        let description: String?
        let buckets: [AntigravityQuotaBucket]?
    }

    private struct AntigravityQuotaBucket: Decodable, Sendable {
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

    private struct AntigravityModelsResponse: Decodable, Sendable {
        let models: [String: AntigravityModelInfo]?
    }

    private struct AntigravityModelInfo: Decodable, Sendable {
        let quotaInfo: AntigravityQuotaInfo?
        let modelProvider: String?
    }

    private struct AntigravityQuotaInfo: Decodable, Sendable {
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
