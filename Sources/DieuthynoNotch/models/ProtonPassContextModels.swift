//
//  ProtonPassContextModels.swift
//  boringNotch
//
//  App / browser context matching for Proton Pass. The pure ranking algorithms live in
//  `DieuthynoCore` (`ProtonPassFuzzySearch`); this file adapts them to `ProtonPassItem`.
//

import Foundation
import DieuthynoCore

// MARK: - Search & Ranking Engine (adapter over DieuthynoCore)

enum ProtonPassSearchEngine {
    static let sharedWithMeVaultID = ProtonPassFuzzySearch.sharedWithMeVaultID
    static let knownBrowserNames = ProtonPassFuzzySearch.knownBrowserNames
    static let nonBrowserIgnoredApps = ProtonPassFuzzySearch.nonBrowserIgnoredApps
    static let ignoredContextApps = ProtonPassFuzzySearch.ignoredContextApps

    static func normalizedBoostAppName(_ raw: String?) -> String? {
        ProtonPassFuzzySearch.normalizedBoostAppName(raw)
    }

    static func isBrowserAppName(_ raw: String?) -> Bool {
        ProtonPassFuzzySearch.isBrowserAppName(raw)
    }

    /// Lowercased host without a leading `www.`; `nil` for empty input.
    static func normalizedBrowserHost(_ raw: String?) -> String? {
        ProtonPassFuzzySearch.normalizedBrowserHost(raw)
    }

    static func titleWords(_ title: String) -> [String] {
        ProtonPassFuzzySearch.titleWords(title)
    }

    static func primaryDomainLabel(_ host: String) -> String? {
        ProtonPassFuzzySearch.primaryDomainLabel(host)
    }

    static func availableCategories(for items: [ProtonPassItem]) -> [ProtonPassFilterCategory] {
        var result: [ProtonPassFilterCategory] = [.all]
        for category in ProtonPassFilterCategory.allCases where category != .all {
            if items.contains(where: { category.matches($0.type) }) {
                result.append(category)
            }
        }
        return result
    }

    static func filterAndRank(
        items: [ProtonPassItem],
        query: String,
        category: ProtonPassFilterCategory,
        vaultShareId: String?,
        recentIDs: [String],
        frontmostAppName: String?,
        activeBrowserHost: String? = nil
    ) -> [ProtonPassItem] {
        let allowedTypeKeys: Set<String>? = category == .all
            ? nil
            : Set(ProtonPassItemType.allCases.filter { category.matches($0) }.map(\.rawValue))
        return ProtonPassFuzzySearch.filterAndRank(
            items,
            document: { $0.searchDocument },
            query: query,
            allowedTypeKeys: allowedTypeKeys,
            vaultShareId: vaultShareId,
            recentIDs: recentIDs,
            frontmostAppName: frontmostAppName,
            activeBrowserHost: activeBrowserHost
        )
    }
}
