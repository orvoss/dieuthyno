//
//  CLIProxyUsageAntigravity.swift
//  boringNotch
//
//  Antigravity (Gemini 5H + weekly) quota fetch/parse logic for `CLIProxyUsageService`.
//

import Defaults
import Foundation

extension CLIProxyUsageService {
    // MARK: - Antigravity Usage (Gemini 5H + Weekly)

    private nonisolated static let antigravityQuotaSummaryEndpoints = [
        "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
        "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:retrieveUserQuotaSummary",
        "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    ]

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

    nonisolated static func fetchAntigravityUsage(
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
}
