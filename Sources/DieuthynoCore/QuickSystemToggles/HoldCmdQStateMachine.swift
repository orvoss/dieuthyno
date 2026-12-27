import Foundation

/// Current lifecycle phase of an in-flight Hold-⌘Q gesture.
public enum HoldCmdQPhase: Equatable, Sendable {
    case idle
    case holding(bundleID: String, appName: String, startedAtUptime: Double, duration: Double)
    case triggered(bundleID: String)
}

/// Decision produced by `HoldCmdQStateMachine` in response to a `⌘Q` keyDown or timer tick.
public enum HoldCmdQDecision: Equatable, Sendable {
    /// Let the `⌘Q` event pass through untouched (unguarded app or Hold-⌘Q disabled).
    case passThrough
    /// Started holding `⌘Q` for the target app; swallow event and present progress HUD.
    case beganHolding(bundleID: String, appName: String, duration: Double)
    /// Hold is still in progress; swallow event and update progress HUD (`0...1`).
    case continueHolding(bundleID: String, appName: String, progress: Double)
    /// Hold duration elapsed; swallow event and quit the target app.
    case commitQuit(bundleID: String, appName: String)
    /// Quit already committed for this key press; swallow trailing repeats until release.
    case alreadyTriggered
}

/// Pure, deterministic state machine governing Hold-⌘Q quit protection.
public struct HoldCmdQStateMachine: Equatable, Sendable {
    /// Apps that must never be intercepted by Hold-⌘Q.
    public static let neverGuardedBundleIdentifiers: Set<String> = [
        "com.orvoss.dieuthyno",
        "com.apple.finder"
    ]

    public private(set) var phase: HoldCmdQPhase = .idle

    public init() {}

    /// Evaluates whether `bundleIdentifier` is subject to Hold-⌘Q protection under the given filter rules.
    public static func shouldGuardApp(
        bundleIdentifier: String?,
        filterMode: HoldCmdQFilterMode,
        appBundleIdentifiers: [String]
    ) -> Bool {
        guard let raw = bundleIdentifier else { return false }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        guard !neverGuardedBundleIdentifiers.contains(normalized) else { return false }

        let listed = Set(QuickSystemTogglesConfiguration.normalizeBundleIdentifiers(appBundleIdentifiers))
        switch filterMode {
        case .excludeApps:
            return !listed.contains(normalized)
        case .onlySelectedApps:
            return listed.contains(normalized)
        }
    }

    /// Evaluates whether `bundleIdentifier` should be guarded given the full utility configuration.
    public static func shouldGuardApp(
        bundleIdentifier: String?,
        configuration: QuickSystemTogglesConfiguration
    ) -> Bool {
        guard configuration.isEnabled && configuration.holdCmdQEnabled else {
            return false
        }
        return shouldGuardApp(
            bundleIdentifier: bundleIdentifier,
            filterMode: configuration.holdCmdQFilterMode,
            appBundleIdentifiers: configuration.holdCmdQAppBundleIdentifiers
        )
    }

    /// Processes a `⌘Q` keyDown event (initial press or auto-repeat).
    public mutating func handleKeyDown(
        bundleIdentifier: String?,
        appName: String,
        isRepeat: Bool,
        uptime: Double,
        configuration: QuickSystemTogglesConfiguration
    ) -> HoldCmdQDecision {
        // After a committed quit another app comes to the front; the still-held keys must not reach it.
        if isRepeat, case .triggered = phase {
            return .alreadyTriggered
        }

        guard Self.shouldGuardApp(bundleIdentifier: bundleIdentifier, configuration: configuration),
              let rawBundleID = bundleIdentifier
        else {
            phase = .idle
            return .passThrough
        }

        let normalizedBundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? normalizedBundleID : trimmedName
        let duration = QuickSystemTogglesConfiguration.clampHoldDuration(configuration.holdCmdQDurationSeconds)

        switch phase {
        case .idle:
            phase = .holding(
                bundleID: normalizedBundleID,
                appName: resolvedName,
                startedAtUptime: uptime,
                duration: duration
            )
            return .beganHolding(bundleID: normalizedBundleID, appName: resolvedName, duration: duration)

        case .holding(let activeBundleID, let activeAppName, _, _):
            if activeBundleID != normalizedBundleID || !isRepeat {
                phase = .holding(
                    bundleID: normalizedBundleID,
                    appName: resolvedName,
                    startedAtUptime: uptime,
                    duration: duration
                )
                return .beganHolding(bundleID: normalizedBundleID, appName: resolvedName, duration: duration)
            }

            if shouldCommitQuit(atUptime: uptime) {
                phase = .triggered(bundleID: activeBundleID)
                return .commitQuit(bundleID: activeBundleID, appName: activeAppName)
            }

            return .continueHolding(
                bundleID: activeBundleID,
                appName: activeAppName,
                progress: progress(atUptime: uptime)
            )

        case .triggered:
            phase = .holding(
                bundleID: normalizedBundleID,
                appName: resolvedName,
                startedAtUptime: uptime,
                duration: duration
            )
            return .beganHolding(bundleID: normalizedBundleID, appName: resolvedName, duration: duration)
        }
    }

    /// Advances an active hold based on wall-clock uptime (for smooth HUD animation and timer-driven completion).
    /// Returns `nil` when not actively holding.
    public mutating func tick(atUptime uptime: Double) -> HoldCmdQDecision? {
        guard case .holding(let bundleID, let appName, _, _) = phase else {
            return nil
        }

        if shouldCommitQuit(atUptime: uptime) {
            phase = .triggered(bundleID: bundleID)
            return .commitQuit(bundleID: bundleID, appName: appName)
        }

        return .continueHolding(
            bundleID: bundleID,
            appName: appName,
            progress: progress(atUptime: uptime)
        )
    }

    /// Normalized completion ratio in `0...1` at the supplied uptime.
    public func progress(atUptime uptime: Double) -> Double {
        switch phase {
        case .idle:
            return 0
        case .triggered:
            return 1
        case .holding(_, _, let startedAtUptime, let duration):
            guard duration > 0 else { return 1 }
            let elapsed = max(0, uptime - startedAtUptime)
            return min(max(elapsed / duration, 0), 1)
        }
    }

    /// `true` once the current hold has reached or exceeded its target duration.
    public func shouldCommitQuit(atUptime uptime: Double) -> Bool {
        guard case .holding(_, _, let startedAtUptime, let duration) = phase else {
            return false
        }
        return (uptime - startedAtUptime) >= duration
    }

    /// Cancels an active hold or clears `.triggered` when the Q key is released.
    /// Returns `true` if the state machine was not already `.idle`.
    @discardableResult
    public mutating func handleKeyUp() -> Bool {
        let wasActive = phase != .idle
        phase = .idle
        return wasActive
    }

    /// Cancels an active hold or clears `.triggered` when Command is released.
    /// Returns `true` if the state machine transitioned back to `.idle`.
    @discardableResult
    public mutating func handleFlagsChanged(commandPressed: Bool) -> Bool {
        guard !commandPressed else { return false }
        let wasActive = phase != .idle
        phase = .idle
        return wasActive
    }

    /// Unconditionally resets to `.idle`.
    @discardableResult
    public mutating func cancel() -> Bool {
        let wasActive = phase != .idle
        phase = .idle
        return wasActive
    }
}
