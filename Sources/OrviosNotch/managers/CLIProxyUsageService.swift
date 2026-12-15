//
//  CLIProxyUsageService.swift
//  boringNotch
//
//  Native CLIProxyAPI management client for AI Usage (Claude, Antigravity, Codex, Gemini CLI
//  and status-only rows for every other provider CLIProxy has auth files for).
//

import Foundation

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
    nonisolated static func assignUniqueIDs(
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
    nonisolated static func sanitize(_ text: String, key: String, limit: Int = 120) -> String {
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

    nonisolated static func fetchAuthFiles(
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
    nonisolated static func proxyAPICall(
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

    nonisolated static func decodeBody<T: Decodable>(_ type: T.Type, from outcome: ProxyCallOutcome) -> T? {
        guard outcome.isOK, let data = outcome.body?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
