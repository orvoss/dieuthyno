import CoreGraphics
import Foundation
import DieuthynoCore

/// Fallback software dimming controller using CoreGraphics display gamma tables
/// (`CGSetDisplayTransferByFormula`) for external monitors that do not expose DDC/CI controls.
@MainActor
public final class SoftwareDimmingController {
    private nonisolated(unsafe) var activeGammaDisplays: Set<CGDirectDisplayID> = []

    public init() {}

    deinit {
        if !activeGammaDisplays.isEmpty {
            CGDisplayRestoreColorSyncSettings()
        }
    }

    /// Applies smooth software brightness scaling (0.0...1.0) to `displayID`.
    public func applyBrightness(_ normalizedBrightness: Double, to displayID: CGDirectDisplayID) {
        let clamped = min(max(normalizedBrightness, 0), 1)
        if clamped >= 0.995 {
            if activeGammaDisplays.remove(displayID) != nil {
                if activeGammaDisplays.isEmpty {
                    CGDisplayRestoreColorSyncSettings()
                } else {
                    CGSetDisplayTransferByFormula(displayID, 0, 1, 1, 0, 1, 1, 0, 1, 1)
                }
            }
            return
        }

        let scale = Float(DisplayControlEngine.softwareGammaScale(forNormalizedBrightness: clamped))
        let result = CGSetDisplayTransferByFormula(
            displayID,
            0, scale, 1,
            0, scale, 1,
            0, scale, 1
        )
        if result == .success {
            activeGammaDisplays.insert(displayID)
        }
    }

    /// Restores gamma for a single display cleanly if it was software-dimmed.
    public func restore(displayID: CGDirectDisplayID) {
        guard activeGammaDisplays.remove(displayID) != nil else { return }
        if activeGammaDisplays.isEmpty {
            CGDisplayRestoreColorSyncSettings()
        } else {
            CGSetDisplayTransferByFormula(displayID, 0, 1, 1, 0, 1, 1, 0, 1, 1)
        }
    }

    /// Restores macOS ColorSync gamma tables across all dimmed displays cleanly.
    public func restoreAll() {
        guard !activeGammaDisplays.isEmpty else { return }
        activeGammaDisplays.removeAll()
        CGDisplayRestoreColorSyncSettings()
    }
}
