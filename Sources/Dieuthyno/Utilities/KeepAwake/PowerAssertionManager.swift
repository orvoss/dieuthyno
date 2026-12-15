import Foundation
import IOKit.pwr_mgt
import DieuthynoCore

/// Manages a single IOKit power management sleep assertion (`IOPMAssertionCreateWithName`).
/// Unconditionally releases any held assertion on `release()` or `deinit`.
public final class PowerAssertionManager {
    private var assertionID: IOPMAssertionID = 0
    private var activeMode: KeepAwakeSleepMode?

    public var isHoldingAssertion: Bool {
        activeMode != nil && assertionID != 0
    }

    public init() {}

    deinit {
        release()
    }

    @discardableResult
    public func acquire(mode: KeepAwakeSleepMode) -> Bool {
        if activeMode == mode && assertionID != 0 {
            return true
        }

        release()

        let assertionType: CFString
        switch mode {
        case .preventDisplaySleep:
            assertionType = kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        case .preventSystemSleep:
            assertionType = kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
        }

        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "dieuthyno Keep Awake" as CFString,
            &newID
        )

        guard result == kIOReturnSuccess else {
            assertionID = 0
            activeMode = nil
            return false
        }

        assertionID = newID
        activeMode = mode
        return true
    }

    public func release() {
        guard assertionID != 0 else {
            activeMode = nil
            return
        }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        activeMode = nil
    }
}
