import Foundation

/// Adaptive polling regime selected for the next FotMob refresh cycle.
public enum FotMobPollingPhase: Equatable, Sendable {
    case live
    case kickoffImminent
    case matchDay
    case idle
    case errorBackoff(attempt: Int)
}

/// Output of `FotMobPollingPolicy` describing both the delay and why it was chosen.
public struct FotMobPollingDecision: Equatable, Sendable {
    public let interval: TimeInterval
    public let phase: FotMobPollingPhase

    public init(interval: TimeInterval, phase: FotMobPollingPhase) {
        self.interval = interval
        self.phase = phase
    }
}

/// Pure-Swift adaptive polling schedule and error backoff calculator for FotMob.
public enum FotMobPollingPolicy {
    /// Window before kickoff treated as imminent (15 minutes).
    public static let imminentBeforeKickoffSeconds: TimeInterval = 15 * 60
    /// Window after scheduled kickoff treated as imminent when the match has not yet finished (130 minutes).
    public static let imminentAfterKickoffSeconds: TimeInterval = 130 * 60
    /// Polling cadence during the kickoff-imminent window (60 seconds).
    public static let imminentPollSeconds: TimeInterval = 60

    /// Window before kickoff treated as match day (24 hours).
    public static let matchDayWindowSeconds: TimeInterval = 24 * 60 * 60
    /// Polling cadence on match day (15 minutes).
    public static let matchDayPollSeconds: TimeInterval = 15 * 60

    /// Progressive backoff intervals on consecutive failures: 2m -> 5m -> 15m.
    public static let errorBackoffScheduleSeconds: [TimeInterval] = [120, 300, 900]

    /// Computes the next polling interval and phase from the latest snapshot, user configuration, and failure count.
    public static func nextPollDecision(
        snapshot: FotMobTeamSnapshot?,
        configuration: FotMobConfiguration,
        consecutiveFailures: Int = 0,
        now: Date = Date()
    ) -> FotMobPollingDecision {
        if consecutiveFailures > 0 {
            let index = min(consecutiveFailures - 1, errorBackoffScheduleSeconds.count - 1)
            return FotMobPollingDecision(
                interval: errorBackoffScheduleSeconds[index],
                phase: .errorBackoff(attempt: consecutiveFailures)
            )
        }

        if snapshot?.isLive == true {
            let seconds = FotMobConfiguration.clampLiveRefreshSeconds(configuration.liveRefreshSeconds)
            return FotMobPollingDecision(
                interval: TimeInterval(seconds),
                phase: .live
            )
        }

        if let kickoff = snapshot?.nextMatch?.kickoff {
            let secondsUntilKickoff = kickoff.timeIntervalSince(now)
            if secondsUntilKickoff <= imminentBeforeKickoffSeconds
                && secondsUntilKickoff >= -imminentAfterKickoffSeconds {
                return FotMobPollingDecision(
                    interval: imminentPollSeconds,
                    phase: .kickoffImminent
                )
            }

            if secondsUntilKickoff > imminentBeforeKickoffSeconds
                && secondsUntilKickoff <= matchDayWindowSeconds {
                return FotMobPollingDecision(
                    interval: matchDayPollSeconds,
                    phase: .matchDay
                )
            }
        }

        let idleMinutes = FotMobConfiguration.clampIdleRefreshMinutes(configuration.idleRefreshMinutes)
        return FotMobPollingDecision(
            interval: TimeInterval(idleMinutes * 60),
            phase: .idle
        )
    }

    /// Convenience wrapper returning only the delay in seconds.
    public static func nextPollInterval(
        snapshot: FotMobTeamSnapshot?,
        configuration: FotMobConfiguration,
        consecutiveFailures: Int = 0,
        now: Date = Date()
    ) -> TimeInterval {
        nextPollDecision(
            snapshot: snapshot,
            configuration: configuration,
            consecutiveFailures: consecutiveFailures,
            now: now
        ).interval
    }
}
