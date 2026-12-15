//
//  CLIProxyUsageProviders.swift
//  boringNotch
//
//  Per-provider usage fetch/parse logic (Claude, Codex, Gemini CLI, status-only) for `CLIProxyUsageService`.
//

import Foundation

extension CLIProxyUsageService {
    // MARK: - Claude Usage (5h + 7d Weekly)

    nonisolated static func fetchClaudeUsage(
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

    nonisolated static func parseClaudeFallbackSignals(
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
    // MARK: - Codex / OpenAI (ChatGPT usage)

    nonisolated static func fetchCodexUsage(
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

    nonisolated static func fetchGeminiCLIUsage(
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
    nonisolated static func statusOnlyItem(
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
}
