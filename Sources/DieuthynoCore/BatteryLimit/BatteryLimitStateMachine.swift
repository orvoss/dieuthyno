import Foundation

/// Immutable reading of the system's internal battery state.
public struct BatterySnapshot: Equatable, Sendable {
    public var hasBattery: Bool
    public var levelPercent: Int
    public var isPluggedIn: Bool
    public var isCharging: Bool

    public init(
        hasBattery: Bool = true,
        levelPercent: Int = 0,
        isPluggedIn: Bool = false,
        isCharging: Bool = false
    ) {
        self.hasBattery = hasBattery
        self.levelPercent = min(max(levelPercent, 0), 100)
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
    }

    public static let noBattery = BatterySnapshot(
        hasBattery: false,
        levelPercent: 0,
        isPluggedIn: true,
        isCharging: false
    )
}

/// Hardware action requested by `BatteryLimitStateMachine`.
public enum ChargeHardwareAction: Equatable, Sendable {
    case noChange
    case inhibitCharging(limitPercent: Int)
    case allowCharging
}

/// How the active backend enforces charge limits.
public enum ChargeEnforcementMode: Equatable, Sendable {
    /// Binary charge-inhibit switch (`CHTE`, `CH0B`/`CH0C`): toggled on only once battery reaches `limitPercent`
    /// and released with software hysteresis at `resumeThresholdPercent`.
    case softwareInhibit
    /// Firmware/OS target ceiling (`PowerUI`, `BCLM`): keeps the target percentage programmed continuously
    /// while enabled so macOS/firmware enforces the limit even below the target and across sleep.
    case hardwareTarget
}

/// High-level state of the Charge Limit controller for UI presentation.
public enum BatteryLimitPhase: Equatable, Sendable {
    case unavailable
    case disabled
    case topUpOverride
    case holdingAtLimit
    case chargingToLimit
    case onBattery
}

/// Pure, deterministic state machine governing when to inhibit or allow battery charging.
///
/// Uses hysteresis (`resumeDeltaPercent`) so charging pauses at `limitPercent` and only resumes
/// once the battery falls to `limitPercent - resumeDeltaPercent` (or when the user raises the limit
/// above the current charge level, enables Top Up to 100%, or disables the utility).
public struct BatteryLimitStateMachine: Sendable {
    public private(set) var phase: BatteryLimitPhase = .disabled
    public private(set) var isHardwareInhibited: Bool = false
    public private(set) var isTopUpActive: Bool = false
    public private(set) var lastAppliedLimitPercent: Int?

    public init() {}

    /// Seeds the state machine with the known hardware charge-inhibit state (e.g. from `--status`).
    public mutating func syncHardwareState(isInhibited: Bool, appliedLimitPercent: Int? = nil) {
        self.isHardwareInhibited = isInhibited
        self.lastAppliedLimitPercent = isInhibited ? appliedLimitPercent : nil
    }

    /// Enables or cancels a one-shot "Top Up to 100%" override.
    public mutating func setTopUpActive(_ active: Bool) {
        self.isTopUpActive = active
    }

    public mutating func evaluate(
        snapshot: BatterySnapshot,
        configuration: BatteryLimitConfiguration,
        enforcementMode: ChargeEnforcementMode = .softwareInhibit
    ) -> ChargeHardwareAction {
        guard snapshot.hasBattery else {
            isTopUpActive = false
            phase = .unavailable
            return .noChange
        }

        guard configuration.isEnabled else {
            isTopUpActive = false
            phase = .disabled
            if isHardwareInhibited {
                isHardwareInhibited = false
                lastAppliedLimitPercent = nil
                return .allowCharging
            }
            return .noChange
        }

        let limit = BatteryLimitConfiguration.clampLimit(configuration.limitPercent)

        // Auto-clear one-shot Top Up when unplugged, once 100% is reached, or if limit is unrestricted.
        if isTopUpActive {
            if !snapshot.isPluggedIn || snapshot.levelPercent >= 100 || limit >= 100 {
                isTopUpActive = false
            } else {
                phase = .topUpOverride
                if isHardwareInhibited {
                    isHardwareInhibited = false
                    lastAppliedLimitPercent = nil
                    return .allowCharging
                }
                return .noChange
            }
        }

        // A 100% limit means unrestricted charging.
        if limit >= 100 {
            phase = snapshot.isPluggedIn ? .chargingToLimit : .onBattery
            if isHardwareInhibited {
                isHardwareInhibited = false
                lastAppliedLimitPercent = nil
                return .allowCharging
            }
            return .noChange
        }

        if enforcementMode == .hardwareTarget {
            if !snapshot.isPluggedIn {
                phase = .onBattery
            } else if snapshot.levelPercent >= limit {
                phase = .holdingAtLimit
            } else {
                phase = .chargingToLimit
            }

            if !isHardwareInhibited || lastAppliedLimitPercent != limit {
                isHardwareInhibited = true
                lastAppliedLimitPercent = limit
                return .inhibitCharging(limitPercent: limit)
            }
            return .noChange
        }

        // Determine whether charging should be inhibited with hysteresis.
        let shouldInhibit: Bool
        if snapshot.levelPercent >= limit {
            shouldInhibit = true
        } else if isHardwareInhibited {
            // If the user explicitly raised the limit above our current level, allow immediately
            // rather than waiting for hysteresis below the old limit.
            if let previousLimit = lastAppliedLimitPercent, limit > previousLimit {
                shouldInhibit = false
            } else {
                // Stay inhibited until battery drops to or below the resume threshold.
                shouldInhibit = snapshot.levelPercent > configuration.resumeThresholdPercent
            }
        } else {
            shouldInhibit = false
        }

        if shouldInhibit {
            phase = snapshot.isPluggedIn ? .holdingAtLimit : .onBattery
            lastAppliedLimitPercent = limit
            if !isHardwareInhibited {
                isHardwareInhibited = true
                return .inhibitCharging(limitPercent: limit)
            }
            return .noChange
        } else {
            phase = snapshot.isPluggedIn ? .chargingToLimit : .onBattery
            if isHardwareInhibited {
                isHardwareInhibited = false
                lastAppliedLimitPercent = nil
                return .allowCharging
            }
            return .noChange
        }
    }
}
