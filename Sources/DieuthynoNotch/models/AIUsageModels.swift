//
//  AIUsageModels.swift
//  boringNotch
//

import Defaults
import SwiftUI

// MARK: - AI Usage Defaults Keys (Workstream B)

extension Defaults.Keys {
    /// Allow the local `codexbar` CLI to be auto-detected and spawned. Turn off to rely on CLIProxy only.
    static let enableLocalCodexBar = Key<Bool>("enableLocalCodexBar", default: true)
    /// Include non-Gemini Antigravity quota groups (default: Gemini 5H + weekly only).
    static let aiUsageAntigravityAllModels = Key<Bool>("aiUsageAntigravityAllModels", default: false)
    /// Per-account hide list (`AIProviderUsage.id` values).
    static let aiUsageHiddenProviderIDs = Key<[String]>("aiUsageHiddenProviderIDs", default: [])
    /// Per-account custom order (`AIProviderUsage.id` values, first = top).
    static let aiUsageProviderOrder = Key<[String]>("aiUsageProviderOrder", default: [])
    /// Per-account alert threshold in percent used. Missing = 80 (default), 0 = alerts off.
    static let aiUsageAlertThresholds = Key<[String: Double]>("aiUsageAlertThresholds", default: [:])
}

enum AIUsageClosedNotchStyle: String, CaseIterable, Defaults.Serializable, Sendable {
    case wings = "wings"
    case bar = "bar"

    var displayName: String {
        switch self {
        case .wings: return "Beside notch (wings)"
        case .bar: return "Below notch (all accounts bar)"
        }
    }
}

enum AIProviderKind: Hashable, Equatable, Sendable {
    case claude
    case codex
    case gemini
    case antigravity
    case cursor
    case copilot
    case grok
    case openrouter
    case zai
    case other(String)

    init(rawID: String) {
        let normalized = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "claude", "anthropic", "claude-code":
            self = .claude
        case "codex", "openai", "chatgpt":
            self = .codex
        case "gemini", "google", "google-gemini", "gemini-cli", "gemini_cli", "geminicli":
            self = .gemini
        case "antigravity", "google-antigravity", "agy":
            self = .antigravity
        case "cursor":
            self = .cursor
        case "copilot", "github-copilot":
            self = .copilot
        case "grok", "xai":
            self = .grok
        case "openrouter":
            self = .openrouter
        case "zai", "z.ai", "glm":
            self = .zai
        default:
            self = .other(rawID)
        }
    }

    var displayName: String {
        switch self {
        case .claude: return "CLAUDE"
        case .codex: return "CODEX"
        case .gemini: return "GEMINI"
        case .antigravity: return "ANTIGRAVITY"
        case .cursor: return "CURSOR"
        case .copilot: return "COPILOT"
        case .grok: return "GROK"
        case .openrouter: return "ROUTER"
        case .zai: return "Z.AI"
        case .other(let name): return name.uppercased()
        }
    }

    var accentColor: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)      // #D97757
        case .codex: return Color(red: 0.06, green: 0.64, blue: 0.50)       // #10A37F
        case .gemini: return Color(red: 0.31, green: 0.60, blue: 0.95)      // #4E9AF1
        case .antigravity: return Color(red: 0.50, green: 0.48, blue: 0.98) // #807AFA
        case .cursor: return Color(red: 0.89, green: 0.91, blue: 0.94)      // #E2E8F0
        case .copilot: return Color(red: 0.65, green: 0.55, blue: 0.98)     // #A78BFA
        case .grok: return Color(red: 0.95, green: 0.96, blue: 0.96)        // #F3F4F6
        case .openrouter: return Color(red: 0.48, green: 0.64, blue: 0.97)  // #7AA2F7
        case .zai: return Color(red: 0.45, green: 0.85, blue: 0.79)         // #73DAC9
        case .other: return Color(red: 0.60, green: 0.75, blue: 0.95)
        }
    }

    var sortOrder: Int {
        switch self {
        case .claude: return 0
        case .codex: return 1
        case .gemini: return 2
        case .antigravity: return 3
        case .cursor: return 4
        case .copilot: return 5
        case .grok: return 6
        case .openrouter: return 7
        case .zai: return 8
        case .other: return 9
        }
    }

    var canonicalID: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .antigravity: return "antigravity"
        case .cursor: return "cursor"
        case .copilot: return "copilot"
        case .grok: return "grok"
        case .openrouter: return "openrouter"
        case .zai: return "zai"
        case .other(let raw): return raw.lowercased()
        }
    }
}

struct AIUsageWindow: Equatable, Sendable {
    let usedPercent: Double
    let windowMinutes: Int?
    let resetsAt: Date?
    let resetDescription: String?
    let customTag: String?

    init(
        usedPercent: Double,
        windowMinutes: Int?,
        resetsAt: Date?,
        resetDescription: String?,
        customTag: String? = nil
    ) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
        self.customTag = customTag
    }

    var clampedUsedPercent: Double {
        min(max(usedPercent, 0), 100)
    }

    var remainingPercent: Double {
        max(0, 100 - clampedUsedPercent)
    }

    var windowTag: String? {
        if let customTag, !customTag.isEmpty {
            return customTag
        }
        guard let minutes = windowMinutes, minutes > 0 else { return nil }
        if minutes < 60 {
            return "\(minutes)m"
        } else if minutes < 1440 {
            return "\(minutes / 60)h"
        } else {
            return "\(minutes / 1440)d"
        }
    }

    func formattedReset(relativeTo now: Date = Date()) -> String? {
        if clampedUsedPercent <= 0 && (resetDescription == nil || resetDescription?.isEmpty == true) {
            return nil
        }
        if let resetsAt {
            let delta = resetsAt.timeIntervalSince(now)
            if delta <= 0 {
                return "reset"
            }
            let totalMinutes = Int(delta / 60)
            let days = totalMinutes / 1440
            let hours = (totalMinutes % 1440) / 60
            let mins = totalMinutes % 60
            if days > 0 {
                return "\(days)d \(hours)h"
            } else if hours > 0 {
                return "\(hours)h \(mins)m"
            } else {
                return "\(max(1, mins))m"
            }
        }
        if let desc = resetDescription, !desc.isEmpty {
            return desc
        }
        return nil
    }

    private final class ISO8601FallbackParser: @unchecked Sendable {
        static let shared = ISO8601FallbackParser()

        private let lock = NSLock()
        private let fracFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        private let baseFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        func parse(_ value: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            if let date = fracFormatter.date(from: value) {
                return date
            }
            if let date = baseFormatter.date(from: value) {
                return date
            }
            // Handle high-precision fractional seconds (e.g. microseconds like .209518+00:00)
            if let dotIndex = value.firstIndex(of: ".") {
                let afterDot = value.index(after: dotIndex)
                var suffixStart = afterDot
                while suffixStart < value.endIndex && value[suffixStart].isNumber {
                    suffixStart = value.index(after: suffixStart)
                }
                let stripped = String(value[..<dotIndex]) + String(value[suffixStart...])
                if let date = baseFormatter.date(from: stripped) {
                    return date
                }
            }
            return nil
        }
    }

    static func parseISO8601(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle().parse(trimmed) {
            return date
        }

        return ISO8601FallbackParser.shared.parse(trimmed)
    }
}

struct AIProviderCost: Equatable, Sendable {
    let used: Double?
    let limit: Double?
    let balance: Double?
    let currencyCode: String

    var formattedSummary: String? {
        let symbol = currencyCode.uppercased() == "USD" ? "$" : "\(currencyCode) "
        if let used, let limit, limit > 0 {
            return String(format: "%@%.2f/%@%.0f", symbol, used, symbol, limit)
        }
        if let balance {
            return String(format: "%@%.2f left", symbol, balance)
        }
        if let used, used > 0 {
            return String(format: "%@%.2f", symbol, used)
        }
        return nil
    }
}

struct AIProviderUsage: Identifiable, Equatable, Sendable {
    let id: String
    let kind: AIProviderKind
    let primary: AIUsageWindow?
    let secondary: AIUsageWindow?
    let tertiary: AIUsageWindow?
    let cost: AIProviderCost?
    let planLabel: String?
    let accountEmail: String?
    let errorMessage: String?
    let source: String?
    /// Short status line for accounts with no quota windows (e.g. "Account active").
    let statusNote: String?
    /// True when this item is the last known good value re-shown after a failed refresh.
    let isStale: Bool

    init(
        id: String,
        kind: AIProviderKind,
        primary: AIUsageWindow?,
        secondary: AIUsageWindow?,
        tertiary: AIUsageWindow?,
        cost: AIProviderCost?,
        planLabel: String?,
        accountEmail: String?,
        errorMessage: String?,
        source: String? = nil,
        statusNote: String? = nil,
        isStale: Bool = false
    ) {
        self.statusNote = statusNote
        self.isStale = isStale
        self.id = id
        self.kind = kind
        self.primary = primary
        self.secondary = secondary
        self.tertiary = tertiary
        self.cost = cost
        self.planLabel = planLabel
        self.accountEmail = accountEmail
        self.errorMessage = errorMessage
        self.source = source
    }

    var shortAccountLabel: String? {
        guard let email = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        if let at = email.firstIndex(of: "@") {
            let prefix = String(email[..<at])
            if !prefix.isEmpty { return prefix }
        }
        return email
    }

    var compactAccountTag: String? {
        guard let short = shortAccountLabel else { return nil }
        if short.count <= 4 { return short }
        return String(short.prefix(3))
    }

    var primaryUsedPercent: Double {
        primary?.clampedUsedPercent ?? 0
    }

    var criticalWindow: AIUsageWindow? {
        let base: AIUsageWindow?
        if let primary, let secondary {
            if primary.windowMinutes == secondary.windowMinutes {
                base = secondary.clampedUsedPercent > primary.clampedUsedPercent ? secondary : primary
            } else if secondary.clampedUsedPercent >= 80 && secondary.clampedUsedPercent > primary.clampedUsedPercent {
                base = secondary
            } else {
                base = primary
            }
        } else {
            base = primary ?? secondary
        }
        // A nearly exhausted third window (e.g. a per-model weekly cap) is critical too.
        if let tertiary, tertiary.clampedUsedPercent >= 80,
           tertiary.clampedUsedPercent > (base?.clampedUsedPercent ?? 0) {
            return tertiary
        }
        return base ?? tertiary
    }

    /// Highest used percent across all windows (used for alert thresholds).
    var maxUsedPercent: Double {
        [primary, secondary, tertiary].compactMap { $0?.clampedUsedPercent }.max() ?? 0
    }

    /// True when the item carries real quota/cost data (as opposed to an error or a bare status row).
    var hasUsageData: Bool {
        errorMessage == nil && (primary != nil || secondary != nil || tertiary != nil || cost != nil)
    }

    /// Copy of this item flagged as last-known-good (stale) data.
    func markingStale() -> AIProviderUsage {
        AIProviderUsage(
            id: id, kind: kind, primary: primary, secondary: secondary, tertiary: tertiary,
            cost: cost, planLabel: planLabel, accountEmail: accountEmail, errorMessage: errorMessage,
            source: source, statusNote: statusNote, isStale: true
        )
    }

    /// Copy of this item with a different id (used to guarantee unique ids).
    func withID(_ newID: String) -> AIProviderUsage {
        AIProviderUsage(
            id: newID, kind: kind, primary: primary, secondary: secondary, tertiary: tertiary,
            cost: cost, planLabel: planLabel, accountEmail: accountEmail, errorMessage: errorMessage,
            source: source, statusNote: statusNote, isStale: isStale
        )
    }

    var criticalUsedPercent: Double {
        criticalWindow?.clampedUsedPercent ?? 0
    }

    var pickerDisplayName: String {
        let base = kind.displayName.capitalized
        if let short = shortAccountLabel {
            return "\(base) (\(short))"
        }
        return base
    }

    static func barColor(for usedPercent: Double, accent: Color) -> Color {
        if usedPercent >= 85 {
            return Color(red: 0.88, green: 0.42, blue: 0.46) // Omarchy critical #E06C75
        } else if usedPercent >= 65 {
            return Color(red: 0.90, green: 0.75, blue: 0.48) // Omarchy warning #E5C07B
        } else {
            return accent
        }
    }
}

// MARK: - CodexBar CLI JSON Decoding

struct CodexBarProviderPayload: Decodable {
    let provider: String
    let source: String?
    let usage: CodexBarUsageSnapshot?
    let identity: CodexBarIdentity?
    let error: CodexBarErrorPayload?
}

struct CodexBarUsageSnapshot: Decodable {
    let primary: CodexBarRateWindow?
    let secondary: CodexBarRateWindow?
    let tertiary: CodexBarRateWindow?
    let providerCost: CodexBarProviderCost?
    let identity: CodexBarIdentity?
}

struct CodexBarProviderCost: Decodable {
    let used: Double?
    let limit: Double?
    let balance: Double?
    let remaining: Double?
    let currencyCode: String?

    enum CodingKeys: String, CodingKey {
        case used, limit, balance, remaining, currencyCode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func num(_ key: CodingKeys) -> Double? {
            if let d = try? c.decode(Double.self, forKey: key) { return d }
            if let i = try? c.decode(Int.self, forKey: key) { return Double(i) }
            return nil
        }
        used = num(.used)
        limit = num(.limit)
        balance = num(.balance)
        remaining = num(.remaining)
        currencyCode = try? c.decode(String.self, forKey: .currencyCode)
    }

    func toDomain() -> AIProviderCost? {
        if used == nil && limit == nil && balance == nil && remaining == nil { return nil }
        return AIProviderCost(
            used: used,
            limit: limit,
            balance: balance ?? remaining,
            currencyCode: currencyCode ?? "USD"
        )
    }
}

struct CodexBarRateWindow: Decodable {
    let usedPercent: Double?
    let windowMinutes: Int?
    let resetsAt: String?
    let resetDescription: String?

    enum CodingKeys: String, CodingKey {
        case usedPercent
        case windowMinutes
        case resetsAt
        case resetDescription
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let d = try? container.decode(Double.self, forKey: .usedPercent) {
            usedPercent = d
        } else if let i = try? container.decode(Int.self, forKey: .usedPercent) {
            usedPercent = Double(i)
        } else {
            usedPercent = nil
        }
        windowMinutes = try? container.decode(Int.self, forKey: .windowMinutes)
        resetsAt = try? container.decode(String.self, forKey: .resetsAt)
        resetDescription = try? container.decode(String.self, forKey: .resetDescription)
    }

    func toDomain() -> AIUsageWindow? {
        guard let used = usedPercent else { return nil }
        let parsedDate = resetsAt.flatMap { AIUsageWindow.parseISO8601($0) }
        return AIUsageWindow(
            usedPercent: used,
            windowMinutes: windowMinutes,
            resetsAt: parsedDate,
            resetDescription: resetDescription
        )
    }
}

struct CodexBarIdentity: Decodable {
    let providerID: String?
    let loginMethod: String?
    let accountEmail: String?
}

struct CodexBarErrorPayload: Decodable {
    let code: String?
    let kind: String?
    let message: String?
}
