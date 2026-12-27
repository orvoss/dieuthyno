//
//  ProtonPassFuzzySearch.swift
//  DieuthynoCore
//
//  Pure search, ranking, domain matching and URL normalization for Proton Pass items. Works on
//  `ProtonPassSearchDocument` (non-secret, precomputed metadata) so it carries no UI or CLI dependencies.
//

import Foundation

// MARK: - Search Document

/// Non-secret, precomputed search metadata for one Proton Pass item. Everything is computed once at
/// construction so per-keystroke ranking never re-lowercases strings or re-parses URLs.
public struct ProtonPassSearchDocument: Equatable, Hashable, Sendable {
    /// `type` raw value used for logins (`ProtonPassItemType.login`).
    public static let loginTypeKey = "login"

    public let id: String
    public let shareId: String
    /// Raw item type (`login`, `note`, `credit_card`, ...). Only `login` items receive app / host boosts.
    public let typeKey: String
    public let title: String
    public let pinned: Bool
    public let sharedWithMe: Bool
    /// Lowercased, non-secret metadata only (never passwords, note bodies, keys or card numbers).
    public let searchBlob: String

    public let searchTitle: String
    public let searchTitleWords: [String]
    public let searchTitleCompact: String
    public let searchHosts: [String]
    public let searchDomainLabels: [String]
    public let searchSubtitleFields: [String]
    public let searchPrimaryHost: String

    public var isLogin: Bool { typeKey == Self.loginTypeKey }

    public init(
        id: String,
        shareId: String,
        typeKey: String,
        title: String,
        pinned: Bool,
        sharedWithMe: Bool,
        searchBlob: String,
        username: String?,
        email: String?,
        summary: String?,
        urls: [String]
    ) {
        self.id = id
        self.shareId = shareId
        self.typeKey = typeKey
        self.title = title
        self.pinned = pinned
        self.sharedWithMe = sharedWithMe
        self.searchBlob = searchBlob

        let lowerTitle = title.lowercased()
        self.searchTitle = lowerTitle
        self.searchTitleWords = ProtonPassFuzzySearch.titleWords(lowerTitle)
        self.searchTitleCompact = lowerTitle.replacingOccurrences(of: " ", with: "")

        var hosts: [String] = []
        for raw in urls {
            if let host = ProtonPassFuzzySearch.extractHost(from: raw)?.lowercased(), !hosts.contains(host) {
                hosts.append(host)
            }
        }
        self.searchHosts = hosts
        self.searchPrimaryHost = hosts.first ?? ""
        self.searchDomainLabels = hosts.compactMap(ProtonPassFuzzySearch.primaryDomainLabel)

        var subtitleFields: [String] = []
        if let username { subtitleFields.append(username.lowercased()) }
        if let email { subtitleFields.append(email.lowercased()) }
        if let summary { subtitleFields.append(summary.lowercased()) }
        subtitleFields.append(contentsOf: hosts)
        self.searchSubtitleFields = subtitleFields
    }
}

// MARK: - Search & Ranking Engine

public enum ProtonPassFuzzySearch {
    public static let sharedWithMeVaultID = "__shared_with_me__"

    /// Lowercased names of web browsers. A browser's *name* says nothing about which login the user wants,
    /// but the host of its active tab does (see `browserHostBoost`).
    public static let knownBrowserNames: Set<String> = [
        "safari", "safari technology preview", "google chrome", "chrome", "arc", "firefox", "brave browser", "brave",
        "microsoft edge", "edge", "orion", "zen", "zen browser", "vivaldi", "opera",
        "chromium", "helium", "dia",
    ]

    /// Lowercased system / self app names that never indicate a login.
    public static let nonBrowserIgnoredApps: Set<String> = [
        "finder", "boringnotch", "boring.notch", "dieuthyno",
        "loginwindow", "system settings", "system preferences", "spotlight",
    ]

    /// Names that must not boost logins by *app name* (browsers are matched by active-tab host instead).
    public static let ignoredContextApps: Set<String> = knownBrowserNames.union(nonBrowserIgnoredApps)

    // MARK: URL / host normalization

    /// Host of a URL or bare domain with a leading `www.` stripped; `nil` when none can be parsed.
    public static func extractHost(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate), var host = url.host, !host.isEmpty else {
            return nil
        }
        if host.lowercased().hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host
    }

    public static func normalizedBoostAppName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard name.count >= 2, !ignoredContextApps.contains(name) else { return nil }
        return name
    }

    public static func isBrowserAppName(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return knownBrowserNames.contains(name)
    }

    /// Lowercased host without a leading `www.`; `nil` for empty input.
    public static func normalizedBrowserHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host.isEmpty ? nil : host
    }

    // MARK: Filtering & ranking

    /// Filters `elements` by item type / vault, then ranks them for `query`.
    ///
    /// - Parameters:
    ///   - allowedTypeKeys: item type raw values that pass the category filter; `nil` allows every type.
    ///   - vaultShareId: restricts to one vault, or to shared items for `sharedWithMeVaultID`.
    public static func filterAndRank<Element>(
        _ elements: [Element],
        document: (Element) -> ProtonPassSearchDocument,
        query: String,
        allowedTypeKeys: Set<String>?,
        vaultShareId: String?,
        recentIDs: [String],
        frontmostAppName: String?,
        activeBrowserHost: String? = nil
    ) -> [Element] {
        let scoped = elements.filter { element in
            let doc = document(element)
            if let allowedTypeKeys, !allowedTypeKeys.contains(doc.typeKey) { return false }
            if let vaultShareId {
                if vaultShareId == sharedWithMeVaultID { return doc.sharedWithMe }
                return doc.shareId == vaultShareId
            }
            return true
        }

        var recentRanks: [String: Int] = [:]
        for (idx, id) in recentIDs.enumerated() where recentRanks[id] == nil {
            recentRanks[id] = idx
        }

        let normalizedApp = normalizedBoostAppName(frontmostAppName)
        let browserHost = normalizedBrowserHost(activeBrowserHost)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if trimmedQuery.isEmpty {
            let decorated = scoped.map { element -> (element: Element, doc: ProtonPassSearchDocument, boost: Int, recent: Int?) in
                let doc = document(element)
                return (
                    element: element,
                    doc: doc,
                    boost: frontmostAppBoost(for: doc, normalizedAppName: normalizedApp)
                        + browserHostBoost(for: doc, normalizedHost: browserHost),
                    recent: recentRanks[doc.id]
                )
            }
            return decorated.sorted { lhs, rhs in
                if lhs.boost != rhs.boost { return lhs.boost > rhs.boost }
                switch (lhs.recent, rhs.recent) {
                case let (l?, r?) where l != r: return l < r
                case (.some, .none): return true
                case (.none, .some): return false
                default: break
                }
                if lhs.doc.pinned != rhs.doc.pinned { return lhs.doc.pinned }
                return lhs.doc.title.localizedCaseInsensitiveCompare(rhs.doc.title) == .orderedAscending
            }.map(\.element)
        }

        let tokens = trimmedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(element: Element, doc: ProtonPassSearchDocument, score: Int)] = []
        for element in scoped {
            let doc = document(element)
            if let score = matchScore(
                document: doc,
                query: trimmedQuery,
                tokens: tokens,
                recentRank: recentRanks[doc.id],
                normalizedAppName: normalizedApp,
                browserHost: browserHost
            ) {
                scored.append((element, doc, score))
            }
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.doc.title.localizedCaseInsensitiveCompare(rhs.doc.title) == .orderedAscending
        }.map(\.element)
    }

    /// Returns `nil` when the document does not match the query. `query` and `tokens` must already be
    /// lowercased/trimmed. Uses only the fields precomputed on `ProtonPassSearchDocument`.
    public static func matchScore(
        document: ProtonPassSearchDocument,
        query: String,
        tokens: [String],
        recentRank: Int?,
        normalizedAppName: String?,
        browserHost: String? = nil
    ) -> Int? {
        let title = document.searchTitle
        let host = document.searchPrimaryHost
        let blob = document.searchBlob
        let subtitleFields = document.searchSubtitleFields
        var score = 0

        if title == query || (!host.isEmpty && host == query) {
            score += 1000
        } else if title.hasPrefix(query) || (!host.isEmpty && host.hasPrefix(query)) {
            score += 650
        } else if document.searchTitleWords.contains(where: { $0.hasPrefix(query) }) {
            score += 450
        } else if title.contains(query) {
            score += 320
        } else if subtitleFields.contains(where: { $0.contains(query) }) {
            score += 210
        } else if blob.contains(query) {
            score += 130
        }

        // Per-token points; every token must match somewhere (or fuzzily in the title).
        var tokenPoints = 0
        for token in tokens {
            if title.contains(token) {
                tokenPoints += 60
            } else if subtitleFields.contains(where: { $0.contains(token) }) {
                tokenPoints += 40
            } else if blob.contains(token) {
                tokenPoints += 20
            } else if token.count >= 2, isSubsequence(token, in: title) {
                tokenPoints += 8
            } else {
                return nil
            }
        }
        if score == 0 && tokenPoints == 0 { return nil }
        score += tokenPoints

        return finalize(score, document, recentRank, normalizedAppName, normalizedBrowserHost(browserHost))
    }

    private static func finalize(
        _ base: Int,
        _ document: ProtonPassSearchDocument,
        _ recentRank: Int?,
        _ normalizedAppName: String?,
        _ normalizedHost: String?
    ) -> Int {
        var score = base
        if document.pinned { score += 35 }
        if let recentRank { score += max(0, 80 - recentRank * 8) }
        score += frontmostAppBoost(for: document, normalizedAppName: normalizedAppName) / 2
        score += browserHostBoost(for: document, normalizedHost: normalizedHost) / 3
        return score
    }

    /// Boost for logins whose saved website matches the host of the browser's active tab.
    /// Exact host 600, sub/parent-domain 480, same registrable label 260. `normalizedHost` must come from
    /// `normalizedBrowserHost`.
    public static func browserHostBoost(for document: ProtonPassSearchDocument, normalizedHost: String?) -> Int {
        guard document.isLogin,
              let host = normalizedHost, !host.isEmpty,
              !document.searchHosts.isEmpty else { return 0 }

        var best = 0
        for itemHost in document.searchHosts {
            if itemHost == host { return 600 }
            if host.hasSuffix("." + itemHost) || itemHost.hasSuffix("." + host) {
                best = max(best, 480)
            }
        }
        if best == 0, let label = primaryDomainLabel(host), document.searchDomainLabels.contains(label) {
            best = 260
        }
        return best
    }

    public static func frontmostAppBoost(for document: ProtonPassSearchDocument, normalizedAppName: String?) -> Int {
        guard document.isLogin, let app = normalizedAppName, !app.isEmpty else { return 0 }

        var candidates: Set<String> = [app]
        for suffix in [" desktop", " app"] where app.hasSuffix(suffix) {
            let stripped = String(app.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { candidates.insert(stripped) }
        }
        for candidate in candidates {
            let compact = candidate.replacingOccurrences(of: " ", with: "")
            if !compact.isEmpty { candidates.insert(compact) }
        }

        let title = document.searchTitle
        let titleCompact = document.searchTitleCompact
        let labels = document.searchDomainLabels

        // Exact title or primary domain label match.
        for candidate in candidates {
            if title == candidate || titleCompact == candidate { return 240 }
            if labels.contains(candidate) { return 240 }
        }

        // Word / prefix / contains match.
        let words = document.searchTitleWords
        for candidate in candidates where candidate.count >= 2 {
            if words.contains(candidate) || title.hasPrefix(candidate) { return 140 }
            if candidate.count >= 3 {
                if title.contains(candidate) { return 140 }
                if labels.contains(where: { $0.hasPrefix(candidate) || $0.contains(candidate) }) { return 140 }
            }
        }
        return 0
    }

    public static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var idx = needle.startIndex
        for ch in haystack {
            if ch == needle[idx] {
                idx = needle.index(after: idx)
                if idx == needle.endIndex { return true }
            }
        }
        return false
    }

    // MARK: Helpers

    public static func titleWords(_ title: String) -> [String] {
        title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Main registrable label of a host (`app.slack.com` -> `slack`, `login.example.co.uk` -> `example`).
    public static func primaryDomainLabel(_ host: String) -> String? {
        var h = host.lowercased()
        // An IP address has no registrable name.
        let octets = h.split(separator: ".", omittingEmptySubsequences: false)
        if h.contains(":") || (octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }) { return nil }
        let secondLevelTLDs: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac"]
        for prefix in ["app.", "auth.", "login.", "accounts.", "account.", "id.", "sso.", "my.", "web."] where h.hasPrefix(prefix) {
            let rest = h.dropFirst(prefix.count)
            let labels = rest.split(separator: ".").map(String.init)
            // Keep the label when it is the name itself (`web.de`, `my.com.au`).
            let isBareSuffix = labels.count < 2
                || (labels.count == 2 && labels[1].count == 2 && secondLevelTLDs.contains(labels[0]))
            if !isBareSuffix {
                h = String(rest)
            }
            break
        }
        let parts = h.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return parts[0] }
        if parts.count >= 3, let last = parts.last, last.count == 2, secondLevelTLDs.contains(parts[parts.count - 2]) {
            return parts[parts.count - 3]
        }
        return parts[parts.count - 2]
    }
}
