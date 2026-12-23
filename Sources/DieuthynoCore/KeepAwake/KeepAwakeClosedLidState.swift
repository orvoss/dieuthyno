import Foundation

/// Whether closed-lid mode should currently be holding off lid sleep, and if not, why.
public enum KeepAwakeClosedLidState: Equatable, Sendable {
    /// Turned off, or this Mac has no lid.
    case off
    /// Turned on, but no Keep Awake session is running.
    case idle
    case waitingForPower
    case pausedHot
    case active

    public static func evaluate(
        status: KeepAwakeStatus,
        battery: BatterySnapshot,
        isThermallyConstrained: Bool,
        config: KeepAwakeConfiguration
    ) -> KeepAwakeClosedLidState {
        guard config.keepAwakeWithLidClosed && battery.hasBattery else { return .off }
        guard status.shouldHoldAssertion else { return .idle }
        if config.lidClosedOnlyOnPowerAdapter && !battery.isPluggedIn {
            return .waitingForPower
        }
        if config.lidClosedPauseWhenHot && isThermallyConstrained {
            return .pausedHot
        }
        return .active
    }
}
