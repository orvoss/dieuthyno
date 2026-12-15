//
//  AIUsageClosedNotchState.swift
//  boringNotch
//
//  Closed-notch snapshot of AI usage, observed in place of the whole `AIUsageManager`.
//

import Combine
import Foundation

// MARK: - Closed-Notch Snapshot

/// Minimal snapshot for the closed-notch readout. `ContentView` can observe this instead of the
/// whole `AIUsageManager`, so tab-only changes (loading spinners, CLIProxy status text, …) never
/// invalidate the notch view. Values are only re-published when they actually change.
@MainActor
final class AIUsageClosedNotchState: ObservableObject {
    /// Non-hidden accounts that have a usable quota window (what the closed notch may display).
    @Published private(set) var visibleProviders: [AIProviderUsage] = []
    /// True when the closed notch has something to show (respects pinned provider + min-percent setting).
    @Published private(set) var hasClosedNotchContent: Bool = false
    @Published private(set) var isStale: Bool = false
    @Published private(set) var hasError: Bool = false
    /// True when any visible account is at/above its alert threshold.
    @Published private(set) var alertExceeded: Bool = false

    func apply(
        visibleProviders: [AIProviderUsage],
        hasClosedNotchContent: Bool,
        isStale: Bool,
        hasError: Bool,
        alertExceeded: Bool
    ) {
        if self.visibleProviders != visibleProviders { self.visibleProviders = visibleProviders }
        if self.hasClosedNotchContent != hasClosedNotchContent { self.hasClosedNotchContent = hasClosedNotchContent }
        if self.isStale != isStale { self.isStale = isStale }
        if self.hasError != hasError { self.hasError = hasError }
        if self.alertExceeded != alertExceeded { self.alertExceeded = alertExceeded }
    }
}
