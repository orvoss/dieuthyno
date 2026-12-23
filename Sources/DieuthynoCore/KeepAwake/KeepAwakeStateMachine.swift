import Foundation

/// Reason an indefinite Keep Awake session is currently active.
public enum KeepAwakeTrigger: Equatable, Sendable {
    case manual
    case appRunning(bundleID: String)
    case powerAdapter
}

/// High-level evaluated state of Keep Awake at a given point in time.
public enum KeepAwakeStatus: Equatable, Sendable {
    case inactive
    case activeIndefinite(trigger: KeepAwakeTrigger)
    case activeTimed(expiresAt: Date, remainingSeconds: TimeInterval)
    case pausedLowBattery(batteryPercent: Int, thresholdPercent: Int, wasAppTriggered: Bool)

    public var shouldHoldAssertion: Bool {
        switch self {
        case .activeIndefinite, .activeTimed:
            return true
        case .inactive, .pausedLowBattery:
            return false
        }
    }

    public var isSessionActive: Bool {
        switch self {
        case .inactive:
            return false
        case .activeIndefinite, .activeTimed, .pausedLowBattery:
            return true
        }
    }

    public var isTimed: Bool {
        if case .activeTimed = self { return true }
        return false
    }

    public var remainingSeconds: TimeInterval? {
        if case .activeTimed(_, let remaining) = self {
            return remaining
        }
        return nil
    }
}

/// Pure, deterministic state machine managing Keep Awake manual sessions, timed countdowns,
/// app triggers, and low-battery auto-pause guards.
public struct KeepAwakeStateMachine: Equatable, Sendable {
    /// Additional battery percentage above `lowBatteryThresholdPercent` required to resume on battery power.
    public static let lowBatteryResumeHysteresisPercent = 2

    public enum ManualSession: Equatable, Sendable {
        case inactive
        case indefinite
        case timed(expiresAt: Date)
    }

    public private(set) var manualSession: ManualSession = .inactive
    /// Bundle IDs whose auto-trigger was explicitly dismissed by the user until they relaunch.
    public private(set) var suppressedTriggerApps: Set<String> = []
    /// Set when the user stops a session on power, until the adapter is disconnected.
    public private(set) var isPowerTriggerSuppressed: Bool = false
    /// Tracks whether the state machine is currently paused due to low battery to apply resume hysteresis.
    public private(set) var isLowBatteryPaused: Bool = false

    public init() {}

    public mutating func startManual(preset: KeepAwakeDurationPreset, now: Date) {
        switch preset {
        case .indefinite:
            suppressedTriggerApps.removeAll()
            isPowerTriggerSuppressed = false
            manualSession = .indefinite
        case .minutes(let minutes):
            // Preserve suppressed trigger apps across manual timed sessions so dismissed apps
            // do not immediately re-trigger indefinite Keep Awake when the timer expires.
            let seconds = TimeInterval(max(1, minutes) * 60)
            manualSession = .timed(expiresAt: now.addingTimeInterval(seconds))
        }
    }

    public mutating func stop(runningAppBundleIDs: Set<String>, config: KeepAwakeConfiguration) {
        manualSession = .inactive
        isLowBatteryPaused = false
        // `evaluate` clears this straight away if the adapter is not connected.
        isPowerTriggerSuppressed = config.autoActivateOnPowerAdapter
        if config.autoActivateForApps {
            let normalizedRunning = Set(runningAppBundleIDs.map { $0.lowercased() })
            for triggerID in config.triggerAppBundleIdentifiers {
                let lowered = triggerID.lowercased()
                if normalizedRunning.contains(lowered) {
                    suppressedTriggerApps.insert(lowered)
                }
            }
        }
    }

    public mutating func extendSession(byMinutes minutes: Int, now: Date) {
        let delta = TimeInterval(max(1, minutes) * 60)
        switch manualSession {
        case .timed(let expiresAt):
            let base = max(expiresAt, now)
            manualSession = .timed(expiresAt: base.addingTimeInterval(delta))
        case .inactive, .indefinite:
            manualSession = .timed(expiresAt: now.addingTimeInterval(delta))
        }
    }

    /// Evaluates the current session state, expiring elapsed timers and reconciling
    /// running app triggers and low-battery protection.
    @discardableResult
    public mutating func evaluate(
        now: Date,
        battery: BatterySnapshot,
        runningAppBundleIDs: Set<String>,
        config: KeepAwakeConfiguration
    ) -> KeepAwakeStatus {
        let normalizedRunning = Set(runningAppBundleIDs.map { $0.lowercased() })

        // Clear suppression for any trigger app that has terminated so relaunching it re-triggers.
        suppressedTriggerApps = suppressedTriggerApps.intersection(normalizedRunning)

        let isOnPowerAdapter = battery.hasBattery && battery.isPluggedIn
        if !isOnPowerAdapter || !config.autoActivateOnPowerAdapter {
            isPowerTriggerSuppressed = false
        }

        // Expire any elapsed manual timed session.
        if case .timed(let expiresAt) = manualSession, now >= expiresAt {
            manualSession = .inactive
        }

        let isLowBatteryBlocked: Bool
        if config.disableOnLowBattery && battery.hasBattery && !battery.isPluggedIn {
            if isLowBatteryPaused {
                let resumeThreshold = min(100, config.lowBatteryThresholdPercent + Self.lowBatteryResumeHysteresisPercent)
                isLowBatteryBlocked = battery.levelPercent < resumeThreshold
            } else {
                isLowBatteryBlocked = battery.levelPercent <= config.lowBatteryThresholdPercent
            }
        } else {
            isLowBatteryBlocked = false
        }

        // Manual session takes priority over app-triggered sessions.
        switch manualSession {
        case .indefinite:
            if isLowBatteryBlocked {
                isLowBatteryPaused = true
                return .pausedLowBattery(
                    batteryPercent: battery.levelPercent,
                    thresholdPercent: config.lowBatteryThresholdPercent,
                    wasAppTriggered: false
                )
            }
            isLowBatteryPaused = false
            return .activeIndefinite(trigger: .manual)

        case .timed(let expiresAt):
            let remaining = max(0, expiresAt.timeIntervalSince(now))
            if isLowBatteryBlocked {
                isLowBatteryPaused = true
                return .pausedLowBattery(
                    batteryPercent: battery.levelPercent,
                    thresholdPercent: config.lowBatteryThresholdPercent,
                    wasAppTriggered: false
                )
            }
            isLowBatteryPaused = false
            return .activeTimed(expiresAt: expiresAt, remainingSeconds: remaining)

        case .inactive:
            break
        }

        // Check app-based auto-trigger.
        if config.autoActivateForApps {
            for candidate in config.triggerAppBundleIdentifiers {
                let lowered = candidate.lowercased()
                if normalizedRunning.contains(lowered) && !suppressedTriggerApps.contains(lowered) {
                    if isLowBatteryBlocked {
                        isLowBatteryPaused = true
                        return .pausedLowBattery(
                            batteryPercent: battery.levelPercent,
                            thresholdPercent: config.lowBatteryThresholdPercent,
                            wasAppTriggered: true
                        )
                    }
                    isLowBatteryPaused = false
                    return .activeIndefinite(trigger: .appRunning(bundleID: lowered))
                }
            }
        }

        isLowBatteryPaused = false
        if config.autoActivateOnPowerAdapter && isOnPowerAdapter && !isPowerTriggerSuppressed {
            return .activeIndefinite(trigger: .powerAdapter)
        }
        return .inactive
    }

    // MARK: - Formatting

    /// Human-readable countdown string for popovers and status lines (e.g. `"1h 24m"`, `"14:52"`, `"42s"`).
    public static func formatCountdown(seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(seconds)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60

        if hours > 0 {
            if minutes > 0 {
                return "\(hours)h \(minutes)m"
            }
            return "\(hours)h"
        }
        if minutes > 0 {
            return String(format: "%d:%02d", minutes, secs)
        }
        return "\(secs)s"
    }

    /// Compact readout displayed next to the pinned menu bar icon.
    public static func formatMenuBarReadout(status: KeepAwakeStatus) -> String? {
        switch status {
        case .inactive, .pausedLowBattery:
            return nil
        case .activeIndefinite:
            return "∞"
        case .activeTimed(_, let remainingSeconds):
            let totalSeconds = max(0, Int(ceil(remainingSeconds)))
            if totalSeconds < 60 {
                return "\(totalSeconds)s"
            }
            let totalMinutes = (totalSeconds + 59) / 60
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            if hours > 0 {
                return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
            }
            return "\(minutes)m"
        }
    }
}
