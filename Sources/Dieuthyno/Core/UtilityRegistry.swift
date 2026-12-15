import Foundation
import Observation
import DieuthynoCore

public struct RegisteredUtility: Identifiable {
    public let id: String
    public let utility: any DieuthynoUtility

    @MainActor
    public init(utility: any DieuthynoUtility) {
        self.id = utility.descriptor.id
        self.utility = utility
    }
}

@MainActor
@Observable
public final class UtilityRegistry {
    private struct MetadataFingerprint: Equatable {
        let id: String
        let isEnabled: Bool
        let healthState: UtilityHealthState
        let symbolName: String
        let imageKey: String?
    }

    public private(set) var entries: [RegisteredUtility] = []
    public var selectedUtilityID: String?

    /// Increments only when structural or health/enabled/icon metadata changes for any utility.
    /// High-frequency 1 Hz telemetry/progress ticks do NOT bump `metadataRevision`, preventing
    /// Settings and Hub views from re-evaluating all 25 utilities every second.
    public private(set) var metadataRevision: Int = 0

    /// Increments on every utility state change, including high-frequency telemetry ticks.
    public private(set) var liveRevision: Int = 0

    /// Compatibility alias returning `liveRevision`.
    public var stateRevision: Int { liveRevision }

    /// Fired when structural or metadata state changes across the registry.
    @ObservationIgnored
    public var onStateChanged: (() -> Void)?

    /// Fired on every individual utility update with `(utilityID, didMetadataChange)` so consumers
    /// like `StatusBarController` and `BoringNotchBridge` can perform targeted updates.
    @ObservationIgnored
    public var onUtilityUpdated: ((_ utilityID: String?, _ metadataChanged: Bool) -> Void)?

    @ObservationIgnored
    private var lastFingerprints: [String: MetadataFingerprint] = [:]

    public var utilities: [any DieuthynoUtility] {
        entries.map(\.utility)
    }

    public init() {}

    public func register(_ utility: any DieuthynoUtility) {
        guard !entries.contains(where: { $0.id == utility.id }) else { return }
        let utilityID = utility.id
        utility.onStateChange = { [weak self] in
            self?.notifyStateChanged(forUtilityID: utilityID)
        }
        entries.append(RegisteredUtility(utility: utility))
        lastFingerprints[utilityID] = fingerprint(for: utility)
        notifyStateChanged(forUtilityID: utilityID, forceMetadataBump: true)
    }

    public func utility(withID id: String) -> (any DieuthynoUtility)? {
        utilities.first { $0.id == id }
    }

    public var selectedUtility: (any DieuthynoUtility)? {
        guard let selectedUtilityID else { return nil }
        return utility(withID: selectedUtilityID)
    }

    public func startAll() {
        for utility in utilities {
            utility.start()
        }
        notifyStateChanged(forUtilityID: nil, forceMetadataBump: true)
    }

    public func stopAll() {
        for utility in utilities {
            utility.stop()
        }
        notifyStateChanged(forUtilityID: nil, forceMetadataBump: true)
    }

    public func refreshAllPermissions() {
        for utility in utilities {
            utility.refreshPermissions()
        }
        notifyStateChanged(forUtilityID: nil, forceMetadataBump: false)
    }

    public var activeUtilitiesCount: Int {
        utilities.filter { $0.healthState.isHealthyActive }.count
    }

    public var needsAttention: Bool {
        utilities.contains { $0.healthState.needsAttention }
    }

    public var requiresAccessibilityPermission: Bool {
        utilities.contains { $0.isEnabled && $0.requiresAccessibilityPermission }
    }

    public var statusSummary: String {
        if let attentionUtility = utilities.first(where: { $0.healthState.needsAttention }) {
            return "dieuthyno — \(attentionUtility.descriptor.shortName): \(attentionUtility.healthState.statusLabel)"
        }
        let activeNames = utilities
            .filter { $0.healthState.isHealthyActive }
            .map { $0.descriptor.shortName }
        if activeNames.isEmpty {
            return "dieuthyno — No utilities active"
        }
        return "dieuthyno — \(activeNames.joined(separator: ", ")) active"
    }

    public func notifyStateChanged(forUtilityID utilityID: String? = nil, forceMetadataBump: Bool = false) {
        liveRevision &+= 1

        var metadataChanged = forceMetadataBump
        if let utilityID, let utility = utility(withID: utilityID) {
            let current = fingerprint(for: utility)
            if lastFingerprints[utilityID] != current {
                lastFingerprints[utilityID] = current
                metadataChanged = true
            }
        } else {
            for utility in utilities {
                let current = fingerprint(for: utility)
                if lastFingerprints[utility.id] != current {
                    lastFingerprints[utility.id] = current
                    metadataChanged = true
                }
            }
        }

        if metadataChanged {
            metadataRevision &+= 1
            onStateChanged?()
        }
        onUtilityUpdated?(utilityID, metadataChanged)
    }

    private func fingerprint(for utility: any DieuthynoUtility) -> MetadataFingerprint {
        MetadataFingerprint(
            id: utility.id,
            isEnabled: utility.isEnabled,
            healthState: utility.healthState,
            symbolName: utility.menuBarSymbolName,
            imageKey: utility.menuBarImageKey
        )
    }
}
