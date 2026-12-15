//
//  AIUsageManager+Refresh.swift
//  boringNotch
//
//  Polling refresh pipeline for `AIUsageManager` (source detection, CLIProxy/codexbar fetch, snapshot publishing).
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

extension AIUsageManager {
    // MARK: Refresh

    func updateDetectedSources() async {
        let sources = await Self.detectSources(customPath: Defaults[.aiUsageCustomCLIPath])
        guard !Task.isCancelled else { return }
        if detectedCLIPath != sources.path { detectedCLIPath = sources.path }
        if isCodexBarAppInstalled != sources.appInstalled { isCodexBarAppInstalled = sources.appInstalled }
    }

    private nonisolated static func detectSources(customPath: String) async -> (path: String?, appInstalled: Bool) {
        await Task.detached(priority: .utility) { () -> (path: String?, appInstalled: Bool) in
            (AIUsageManager.pathCache.resolve(customPath: customPath), AIUsageManager.detectCodexBarAppInstalled())
        }.value
    }

    func refresh() {
        let customPath = Defaults[.aiUsageCustomCLIPath]
        let localCodexBarEnabled = Defaults[.enableLocalCodexBar]

        let cliProxyEnabled = Defaults[.enableCLIProxy]
        let cliProxyURL = Defaults[.cliProxyBaseURL].trimmingCharacters(in: .whitespacesAndNewlines)
        let cliProxyKey = CLIProxyKeyStore.load()
        let shouldFetchCLIProxy = cliProxyEnabled && !cliProxyURL.isEmpty && !cliProxyKey.isEmpty

        if !shouldFetchCLIProxy {
            cliProxyStatus = cliProxyEnabled ? "Not configured" : "Disabled"
            cliProxyError = nil
            lastProxyItems = []
        }

        isLoading = true

        fetchTask?.cancel()
        fetchTask = Task { [weak self] in
            // Filesystem scanning happens off the main actor (and is cached).
            let sources = await Self.detectSources(customPath: customPath)
            guard let self, !Task.isCancelled else { return }

            if self.detectedCLIPath != sources.path { self.detectedCLIPath = sources.path }
            if self.isCodexBarAppInstalled != sources.appInstalled { self.isCodexBarAppInstalled = sources.appInstalled }

            let codexBarPath = localCodexBarEnabled ? sources.path : nil
            if codexBarPath == nil { self.lastCodexItems = [] }

            guard shouldFetchCLIProxy || codexBarPath != nil else {
                self.providers = []
                self.isStale = false
                self.errorMessage = localCodexBarEnabled
                    ? "Configure CLIProxy or install codexbar"
                    : "Configure CLIProxy or enable local codexbar"
                self.isLoading = false
                self.updateClosedNotchState()
                return
            }

            self.errorMessage = nil

            async let cliProxyResult = Self.fetchCLIProxyIfNeeded(
                enabled: shouldFetchCLIProxy,
                baseURL: cliProxyURL,
                key: cliProxyKey
            )
            async let codexBarResult = Self.fetchCodexBarIfNeeded(at: codexBarPath)

            let (proxyRes, codexRes) = await (cliProxyResult, codexBarResult)
            guard !Task.isCancelled else { return }

            self.isLoading = false

            var proxyItems: [AIProviderUsage] = []
            var codexItems: [AIProviderUsage] = []
            var errors: [String] = []
            var anySuccess = false
            var anyStale = false

            if let proxyRes {
                switch proxyRes {
                case .success(let items):
                    let kept = Self.preservingLastGood(new: items, previous: self.lastProxyItems)
                    proxyItems = kept.items
                    anyStale = anyStale || kept.usedStale
                    anySuccess = true
                    self.lastProxyItems = kept.items
                    self.cliProxyError = nil
                    self.cliProxyStatus = items.isEmpty
                        ? "Connected · 0 active accounts"
                        : "Connected · \(items.count) account\(items.count == 1 ? "" : "s")"
                case .failure(let error):
                    let msg = error.localizedDescription
                    self.cliProxyError = msg
                    self.cliProxyStatus = msg
                    errors.append("CLIProxy: \(msg)")
                    // Keep showing the last good CLIProxy accounts rather than wiping them.
                    if !self.lastProxyItems.isEmpty {
                        proxyItems = self.lastProxyItems.map { $0.markingStale() }
                        anyStale = true
                    }
                }
            }

            if let codexRes {
                switch codexRes {
                case .success(let items):
                    let kept = Self.preservingLastGood(new: items, previous: self.lastCodexItems)
                    codexItems = kept.items
                    anyStale = anyStale || kept.usedStale
                    anySuccess = true
                    self.lastCodexItems = kept.items
                case .failure(let error):
                    if case .cancelled = error { return }
                    errors.append(error.localizedDescription)
                    if !self.lastCodexItems.isEmpty {
                        codexItems = self.lastCodexItems.map { $0.markingStale() }
                        anyStale = true
                    }
                }
            }

            let merged = Self.mergeProviders(cliProxy: proxyItems, codexBar: codexItems)
            let ordered = Self.applyOrder(to: merged, order: Defaults[.aiUsageProviderOrder])

            if anySuccess || !merged.isEmpty {
                if self.providers != ordered { self.providers = ordered }
            }
            if anySuccess {
                self.lastUpdated = Date()
            }
            // With no usable result at all we keep whatever is already on screen, flagged stale.
            self.isStale = anySuccess ? anyStale : (anyStale || !self.providers.isEmpty)
            self.errorMessage = errors.isEmpty ? nil : errors.joined(separator: " · ")
            self.updateClosedNotchState()
        }
    }

    func updateClosedNotchState() {
        let valid = validProviders
        let thresholds = Defaults[.aiUsageAlertThresholds]
        let hasContent = Self.closedNotchProvider(
            valid: valid,
            pinned: Defaults[.aiUsagePinnedProvider],
            minPercent: Defaults[.aiUsageClosedNotchMinPercent]
        ) != nil
        closedNotchState.apply(
            visibleProviders: valid,
            hasClosedNotchContent: hasContent,
            isStale: isStale,
            hasError: errorMessage != nil,
            alertExceeded: valid.contains { Self.isAlertExceeded($0, thresholds: thresholds) }
        )
    }

    private nonisolated static func fetchCLIProxyIfNeeded(
        enabled: Bool,
        baseURL: String,
        key: String
    ) async -> Result<[AIProviderUsage], CLIProxyError>? {
        guard enabled else { return nil }
        return await CLIProxyUsageService.fetchUsage(baseURL: baseURL, managementKey: key)
    }

    private nonisolated static func fetchCodexBarIfNeeded(
        at path: String?
    ) async -> Result<[AIProviderUsage], FetchError>? {
        guard let path else { return nil }
        return await runCodexBarCLI(at: path)
    }
}
