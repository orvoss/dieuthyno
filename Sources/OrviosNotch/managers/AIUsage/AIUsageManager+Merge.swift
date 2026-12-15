//
//  AIUsageManager+Merge.swift
//  boringNotch
//
//  Merging, last-good preservation and ordering of provider usage items for `AIUsageManager`.
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

extension AIUsageManager {
    // MARK: Merge / Order

    /// A single account that failed this refresh keeps its last good values (marked stale).
    nonisolated static func preservingLastGood(
        new: [AIProviderUsage],
        previous: [AIProviderUsage]
    ) -> (items: [AIProviderUsage], usedStale: Bool) {
        guard !previous.isEmpty else { return (new, new.contains { $0.isStale }) }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var usedStale = false
        let items = new.map { item -> AIProviderUsage in
            if item.errorMessage != nil,
               !item.hasUsageData,
               let old = previousByID[item.id],
               old.hasUsageData {
                usedStale = true
                return old.markingStale()
            }
            return item
        }
        return (items, usedStale)
    }

    nonisolated static func mergeProviders(
        cliProxy: [AIProviderUsage],
        codexBar: [AIProviderUsage]
    ) -> [AIProviderUsage] {
        guard !cliProxy.isEmpty else { return uniquifyIDs(codexBar) }
        guard !codexBar.isEmpty else { return uniquifyIDs(cliProxy) }

        func normalizedEmail(_ item: AIProviderUsage) -> String {
            item.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        }

        // Only CLIProxy accounts that actually produced data may suppress CodexBar entries;
        // a failed / status-only CLIProxy item must never hide a working CodexBar item.
        let workingProxy = cliProxy.filter { $0.hasUsageData }
        let proxyKinds = Set(workingProxy.map(\.kind))
        let proxyEmailsByKind: [AIProviderKind: Set<String>] = workingProxy.reduce(into: [:]) { acc, item in
            let email = normalizedEmail(item)
            if !email.isEmpty { acc[item.kind, default: []].insert(email) }
        }

        let filteredCodex = codexBar.filter { item in
            guard proxyKinds.contains(item.kind) else { return true }
            let email = normalizedEmail(item)
            if email.isEmpty {
                // CLIProxy already covers this provider; skip duplicate nameless CodexBar entry
                return false
            }
            if let proxyEmails = proxyEmailsByKind[item.kind], proxyEmails.contains(email) {
                return false
            }
            return true
        }

        // Drop CLIProxy rows that failed when a working CodexBar row covers the same account.
        let workingCodex = filteredCodex.filter { $0.hasUsageData }
        let keptProxy = cliProxy.filter { proxyItem in
            if proxyItem.hasUsageData { return true }
            let email = normalizedEmail(proxyItem)
            return !workingCodex.contains { codexItem in
                guard codexItem.kind == proxyItem.kind else { return false }
                let codexEmail = normalizedEmail(codexItem)
                return email.isEmpty || codexEmail.isEmpty || email == codexEmail
            }
        }

        let sorted = (keptProxy + filteredCodex).sorted { lhs, rhs in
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
        return uniquifyIDs(sorted)
    }

    /// Guarantees globally unique ids (safety net for `ForEach`), keeping first occurrences untouched.
    private nonisolated static func uniquifyIDs(_ items: [AIProviderUsage]) -> [AIProviderUsage] {
        var seen = Set<String>()
        return items.map { item in
            var id = item.id
            if seen.contains(id) {
                var n = 2
                while seen.contains("\(item.id)-\(n)") { n += 1 }
                id = "\(item.id)-\(n)"
            }
            seen.insert(id)
            return id == item.id ? item : item.withID(id)
        }
    }

    /// Stable reorder: accounts in the custom order first (in that order), the rest keep their position after.
    nonisolated static func applyOrder(to items: [AIProviderUsage], order: [String]) -> [AIProviderUsage] {
        guard !order.isEmpty else { return items }
        var rank: [String: Int] = [:]
        for (index, id) in order.enumerated() where rank[id] == nil {
            rank[id] = index
        }
        return items.enumerated()
            .sorted { lhs, rhs in
                let l = rank[lhs.element.id] ?? Int.max
                let r = rank[rhs.element.id] ?? Int.max
                if l != r { return l < r }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
