import Foundation

/// The user's pointer settings from before Mouse Fix changed them.
public struct PointerSettingsSnapshot: Codable, Equatable, Sendable {
    public let mouseAcceleration: Double?
    public let linearPreferenceExisted: Bool
    public let linearPreferenceValue: Bool

    public init(mouseAcceleration: Double?, linearPreferenceExisted: Bool, linearPreferenceValue: Bool) {
        self.mouseAcceleration = mouseAcceleration
        self.linearPreferenceExisted = linearPreferenceExisted
        self.linearPreferenceValue = linearPreferenceValue
    }
}

/// Persists the original snapshot until it has been restored, so a crash or force quit
/// cannot make Mouse Fix's own values look like the user's.
public struct PointerSnapshotStore: Sendable {
    private let store: CodableDefaultsStore<PointerSettingsSnapshot?>

    public init(defaults: UserDefaults = .standard) {
        self.store = CodableDefaultsStore<PointerSettingsSnapshot?>(
            key: "dieuthyno.utility.mouseFix.originalPointerSettings",
            defaults: defaults,
            category: "MouseFix"
        )
    }

    /// A snapshot that has been saved and not yet restored.
    public var pending: PointerSettingsSnapshot? {
        store.load(default: nil)
    }

    /// Returns the pending snapshot, or captures and saves a new one. Call before changing any setting.
    public func pendingOrCapture(_ capture: () -> PointerSettingsSnapshot) -> PointerSettingsSnapshot {
        if let pending {
            return pending
        }
        let snapshot = capture()
        store.save(snapshot)
        return snapshot
    }

    /// Call once the original settings are back in place.
    public func clear() {
        store.remove()
    }
}
