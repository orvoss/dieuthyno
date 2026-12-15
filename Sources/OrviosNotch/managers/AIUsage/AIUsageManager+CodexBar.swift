//
//  AIUsageManager+CodexBar.swift
//  boringNotch
//
//  codexbar CLI discovery, execution and output parsing for `AIUsageManager`.
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

extension AIUsageManager {
    // MARK: codexbar CLI

    nonisolated static func resolveCLIPath(customPath: String) -> String? {
        let fm = FileManager.default
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expanded = NSString(string: trimmedCustom).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }

        let candidates = [
            "/opt/homebrew/bin/codexbar",
            "/usr/local/bin/codexbar",
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
            NSString(string: "~/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI").expandingTildeInPath,
            NSString(string: "~/.local/bin/codexbar").expandingTildeInPath
        ]

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }

        return nil
    }

    enum FetchError: LocalizedError {
        case nonZeroExit(Int32, String)
        case emptyOutput
        case invalidJSON(String)
        case launchFailed(String)
        case timedOut
        case cancelled

        var errorDescription: String? {
            switch self {
            case .nonZeroExit(let code, let detail):
                return detail.isEmpty ? "codexbar exited with code \(code)" : detail
            case .emptyOutput:
                return "codexbar returned empty output"
            case .invalidJSON(let detail):
                return "Invalid JSON from codexbar: \(detail)"
            case .launchFailed(let detail):
                return detail
            case .timedOut:
                return "codexbar timed out"
            case .cancelled:
                return "codexbar cancelled"
            }
        }
    }

    nonisolated static func runCodexBarCLI(at executablePath: String) async -> Result<[AIProviderUsage], FetchError> {
        var env = ProcessInfo.processInfo.environment
        let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(extraPaths):\(existing)"
        } else {
            env["PATH"] = extraPaths
        }

        let runner = CodexBarProcessRunner(
            executablePath: executablePath,
            arguments: ["usage", "--format", "json", "--json-only"],
            environment: env,
            timeout: 20
        )

        // Cancelling the surrounding Task terminates the child (SIGTERM, then SIGKILL).
        let outcome = await withTaskCancellationHandler {
            await runner.run()
        } onCancel: {
            runner.cancel()
        }

        switch outcome {
        case .launchFailed(let detail):
            return .failure(.launchFailed(detail))
        case .finished(let output):
            if output.cancelled || Task.isCancelled {
                return .failure(.cancelled)
            }
            if output.stdout.isEmpty {
                if output.timedOut {
                    return .failure(.timedOut)
                }
                let errStr = String(data: output.stderr.prefix(2000), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if output.uncaughtSignal {
                    return .failure(.nonZeroExit(output.status, "codexbar terminated by signal \(output.status)"))
                }
                if output.status != 0 {
                    return .failure(.nonZeroExit(output.status, String(errStr.prefix(200))))
                }
                return .failure(.emptyOutput)
            }
            return parseCodexBarOutput(output.stdout)
        }
    }

    private nonisolated static func parseCodexBarOutput(_ stdoutData: Data) -> Result<[AIProviderUsage], FetchError> {
        let decoder = JSONDecoder()
        let trimmedData = Data(
            (String(data: stdoutData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).utf8
        )

        func decodePayloads(_ data: Data) throws -> [CodexBarProviderPayload] {
            if let array = try? decoder.decode([CodexBarProviderPayload].self, from: data) {
                return array
            }
            return [try decoder.decode(CodexBarProviderPayload.self, from: data)]
        }

        do {
            let payloads: [CodexBarProviderPayload]
            if let direct = try? decodePayloads(trimmedData) {
                payloads = direct
            } else {
                payloads = try decodePayloads(extractJSONData(from: stdoutData))
            }

            var counts: [String: Int] = [:]
            for payload in payloads {
                counts[payload.provider.lowercased(), default: 0] += 1
            }
            var seenIDs = Set<String>()

            let mapped: [AIProviderUsage] = payloads
                .enumerated()
                .map { idx, payload in
                    let kind = AIProviderKind(rawID: payload.provider)
                    let identity = payload.usage?.identity ?? payload.identity
                    let baseID = payload.provider.lowercased()
                    var id = baseID
                    if (counts[baseID] ?? 0) > 1 {
                        if let email = identity?.accountEmail, !email.isEmpty {
                            id = "\(baseID)-\(email.lowercased())"
                        } else {
                            id = "\(baseID)-\(idx)"
                        }
                    }
                    if seenIDs.contains(id) {
                        id = "\(id)-\(idx)"
                    }
                    seenIDs.insert(id)
                    return AIProviderUsage(
                        id: id,
                        kind: kind,
                        primary: payload.usage?.primary?.toDomain(),
                        secondary: payload.usage?.secondary?.toDomain(),
                        tertiary: payload.usage?.tertiary?.toDomain(),
                        cost: payload.usage?.providerCost?.toDomain(),
                        planLabel: identity?.loginMethod,
                        accountEmail: identity?.accountEmail,
                        errorMessage: payload.error?.message,
                        source: "codexbar"
                    )
                }
                .filter { $0.primary != nil || $0.secondary != nil || $0.tertiary != nil || $0.cost != nil || $0.errorMessage != nil }
                .sorted { lhs, rhs in
                    if lhs.kind.sortOrder != rhs.kind.sortOrder {
                        return lhs.kind.sortOrder < rhs.kind.sortOrder
                    }
                    return lhs.id < rhs.id
                }

            return .success(mapped)
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }
    }

    private nonisolated static func extractJSONData(from data: Data) -> Data {
        guard let str = String(data: data, encoding: .utf8) else { return data }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstArray = trimmed.firstIndex(of: "[")
        let firstObj = trimmed.firstIndex(of: "{")
        let start: String.Index?
        let closer: Character
        switch (firstArray, firstObj) {
        case let (a?, o?):
            if a < o { start = a; closer = "]" } else { start = o; closer = "}" }
        case let (a?, nil):
            start = a; closer = "]"
        case let (nil, o?):
            start = o; closer = "}"
        default:
            return data
        }
        if let start, let end = trimmed.lastIndex(of: closer), start < end {
            return Data(String(trimmed[start...end]).utf8)
        }
        return data
    }
}
