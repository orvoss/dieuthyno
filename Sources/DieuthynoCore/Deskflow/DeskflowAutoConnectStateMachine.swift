import Foundation

/// Live Wi-Fi association state reported by the macOS network monitor.
public enum DeskflowWiFiObservation: Equatable, Sendable {
    /// Wi-Fi is associated with a network whose SSID was read successfully.
    case connected(ssid: String)
    /// Wi-Fi is powered off or not associated with any network (confirmed while authorized).
    case disconnected
    /// macOS Location Services permission is not granted, so the Wi-Fi SSID is redacted.
    /// Auto-connect stays passive and never auto-quits Deskflow while in this state.
    case permissionRequired

    public var ssid: String? {
        if case .connected(let ssid) = self {
            return ssid
        }
        return nil
    }
}

/// Side effect requested by `DeskflowAutoConnectStateMachine.evaluate`.
public enum DeskflowAutoConnectAction: Equatable, Sendable {
    case none
    case startSharing(reasonSSID: String)
    case stopSharing
}

/// High-level evaluated state of network-triggered Deskflow auto-connect.
public enum DeskflowAutoConnectStatus: Equatable, Sendable {
    /// Auto-connect or Deskflow integration is disabled.
    case disabled
    /// Auto-connect is enabled, but no trusted Wi-Fi SSIDs have been added yet.
    case noTrustedNetworks
    /// macOS Location Services permission is required to read the current Wi-Fi SSID.
    case needsLocationPermission
    /// Connected to a trusted Wi-Fi network; Deskflow is running or starting.
    case connectedTrusted(ssid: String)
    /// Connected to a trusted Wi-Fi network, but auto-starting Deskflow failed.
    case startFailed(ssid: String)
    /// Connected to a trusted Wi-Fi network, but the user manually stopped Deskflow.
    /// Auto-start stays suppressed until leaving and rejoining a trusted network.
    case suppressedManualStop(ssid: String)
    /// Off all trusted networks while Deskflow is running; will quit at `quitAt`.
    case pendingQuit(currentSSID: String?, quitAt: Date, remainingSeconds: TimeInterval)
    /// Off all trusted networks and Deskflow is stopped.
    case idleOffNetwork(currentSSID: String?)
    /// Off all trusted networks, but Deskflow was started manually by the user.
    case runningManualOverride(currentSSID: String?)

    public var isPendingQuit: Bool {
        if case .pendingQuit = self { return true }
        return false
    }

    public var quitDeadline: Date? {
        if case .pendingQuit(_, let quitAt, _) = self {
            return quitAt
        }
        return nil
    }
}

/// Result of a single deterministic evaluation step.
public struct DeskflowAutoConnectEvaluation: Equatable, Sendable {
    public let status: DeskflowAutoConnectStatus
    public let action: DeskflowAutoConnectAction
    /// Wall-clock deadline at which the caller should wake once to re-evaluate, if any.
    public let nextDeadline: Date?

    public init(
        status: DeskflowAutoConnectStatus,
        action: DeskflowAutoConnectAction,
        nextDeadline: Date?
    ) {
        self.status = status
        self.action = action
        self.nextDeadline = nextDeadline
    }
}

/// Pure, deterministic state machine for Wi-Fi-triggered Deskflow auto-start and
/// grace-period auto-quit. Uses wall-clock deadlines so macOS sleep/wake behaves accurately
/// with zero background polling.
public struct DeskflowAutoConnectStateMachine: Equatable, Sendable {
    /// Wall-clock time when Deskflow will auto-quit if still off all trusted Wi-Fi networks.
    public private(set) var pendingQuitDeadline: Date?
    /// Lowercased trusted SSID where the user explicitly stopped or quit Deskflow.
    public private(set) var suppressedTrustedSSID: String?
    /// True when the user manually started Deskflow while away from all trusted networks.
    public private(set) var manualStartOverride: Bool = false

    private var triggeredTrustedSSID: String?
    private var failedTrustedSSID: String?
    private var wasSharingActiveOnLastEval: Bool = false

    public init() {}

    /// Records that an automatic start attempt on `ssid` failed (launch error or immediate exit)
    /// so the UI reports the failure instead of green "Auto-connected" without tight retry loops.
    public mutating func recordAutoStartFailed(ssid: String) {
        let normalized = Self.normalizedSSID(ssid)
        failedTrustedSSID = normalized
        triggeredTrustedSSID = normalized
        wasSharingActiveOnLastEval = false
    }

    /// Records an explicit user Start action so automation respects user intent.
    public mutating func recordManualStart(
        observation: DeskflowWiFiObservation,
        config: DeskflowConfiguration
    ) {
        pendingQuitDeadline = nil
        suppressedTrustedSSID = nil
        failedTrustedSSID = nil

        if let normalized = Self.normalizedSSID(observation.ssid),
           config.matchesTrustedWiFiSSID(observation.ssid) {
            manualStartOverride = false
            triggeredTrustedSSID = normalized
        } else {
            manualStartOverride = true
            triggeredTrustedSSID = nil
        }
    }

    /// Records an explicit user Stop action so automation does not immediately relaunch
    /// Deskflow while the Mac remains on the same trusted Wi-Fi network.
    public mutating func recordManualStop(
        observation: DeskflowWiFiObservation,
        config: DeskflowConfiguration
    ) {
        pendingQuitDeadline = nil
        manualStartOverride = false
        failedTrustedSSID = nil
        wasSharingActiveOnLastEval = false

        if let normalized = Self.normalizedSSID(observation.ssid),
           config.matchesTrustedWiFiSSID(observation.ssid) {
            suppressedTrustedSSID = normalized
            triggeredTrustedSSID = normalized
        } else {
            suppressedTrustedSSID = nil
            triggeredTrustedSSID = nil
        }
    }

    /// Evaluates the current Wi-Fi observation and Deskflow runtime state at `now`.
    @discardableResult
    public mutating func evaluate(
        now: Date,
        observation: DeskflowWiFiObservation,
        isSharingActive: Bool,
        config: DeskflowConfiguration
    ) -> DeskflowAutoConnectEvaluation {
        guard config.isEnabled && config.autoConnectEnabled else {
            pendingQuitDeadline = nil
            suppressedTrustedSSID = nil
            manualStartOverride = false
            triggeredTrustedSSID = nil
            failedTrustedSSID = nil
            wasSharingActiveOnLastEval = isSharingActive
            return DeskflowAutoConnectEvaluation(
                status: .disabled,
                action: .none,
                nextDeadline: nil
            )
        }

        guard !config.normalizedTrustedWiFiSSIDs.isEmpty else {
            pendingQuitDeadline = nil
            suppressedTrustedSSID = nil
            triggeredTrustedSSID = nil
            failedTrustedSSID = nil
            if !isSharingActive {
                manualStartOverride = false
            }
            wasSharingActiveOnLastEval = isSharingActive
            return DeskflowAutoConnectEvaluation(
                status: .noTrustedNetworks,
                action: .none,
                nextDeadline: nil
            )
        }

        if case .permissionRequired = observation {
            // Never auto-quit when macOS is redacting the Wi-Fi SSID due to missing Location Services.
            pendingQuitDeadline = nil
            wasSharingActiveOnLastEval = isSharingActive
            return DeskflowAutoConnectEvaluation(
                status: .needsLocationPermission,
                action: .none,
                nextDeadline: nil
            )
        }

        if case .connected(let rawSSID) = observation,
           let cleanedSSID = Self.trimmedNonEmpty(rawSSID),
           config.matchesTrustedWiFiSSID(cleanedSSID) {
            let normalized = cleanedSSID.lowercased()
            pendingQuitDeadline = nil
            manualStartOverride = false

            if suppressedTrustedSSID != normalized {
                suppressedTrustedSSID = nil
            }
            if triggeredTrustedSSID != normalized {
                triggeredTrustedSSID = nil
            }
            if failedTrustedSSID != normalized {
                failedTrustedSSID = nil
            }

            if isSharingActive {
                suppressedTrustedSSID = nil
                failedTrustedSSID = nil
                triggeredTrustedSSID = normalized
                wasSharingActiveOnLastEval = true
                return DeskflowAutoConnectEvaluation(
                    status: .connectedTrusted(ssid: cleanedSSID),
                    action: .none,
                    nextDeadline: nil
                )
            }

            if suppressedTrustedSSID == normalized {
                wasSharingActiveOnLastEval = false
                return DeskflowAutoConnectEvaluation(
                    status: .suppressedManualStop(ssid: cleanedSSID),
                    action: .none,
                    nextDeadline: nil
                )
            }

            if failedTrustedSSID == normalized {
                wasSharingActiveOnLastEval = false
                return DeskflowAutoConnectEvaluation(
                    status: .startFailed(ssid: cleanedSSID),
                    action: .none,
                    nextDeadline: nil
                )
            }

            if triggeredTrustedSSID == normalized {
                if wasSharingActiveOnLastEval {
                    // Deskflow transitioned from running to stopped while staying on the same
                    // trusted network (e.g. user pressed Cmd+Q in Deskflow.app). Respect it.
                    suppressedTrustedSSID = normalized
                    wasSharingActiveOnLastEval = false
                    return DeskflowAutoConnectEvaluation(
                        status: .suppressedManualStop(ssid: cleanedSSID),
                        action: .none,
                        nextDeadline: nil
                    )
                }
                // Launch already requested for this trusted visit; avoid tight retry loops.
                return DeskflowAutoConnectEvaluation(
                    status: .connectedTrusted(ssid: cleanedSSID),
                    action: .none,
                    nextDeadline: nil
                )
            }

            triggeredTrustedSSID = normalized
            wasSharingActiveOnLastEval = false
            return DeskflowAutoConnectEvaluation(
                status: .connectedTrusted(ssid: cleanedSSID),
                action: .startSharing(reasonSSID: cleanedSSID),
                nextDeadline: nil
            )
        }

        // Off all trusted Wi-Fi networks (disconnected or connected to a non-trusted SSID).
        let currentSSID = Self.trimmedNonEmpty(observation.ssid)
        suppressedTrustedSSID = nil
        triggeredTrustedSSID = nil
        failedTrustedSSID = nil

        if !isSharingActive {
            pendingQuitDeadline = nil
            manualStartOverride = false
            wasSharingActiveOnLastEval = false
            return DeskflowAutoConnectEvaluation(
                status: .idleOffNetwork(currentSSID: currentSSID),
                action: .none,
                nextDeadline: nil
            )
        }

        wasSharingActiveOnLastEval = true

        if manualStartOverride {
            pendingQuitDeadline = nil
            return DeskflowAutoConnectEvaluation(
                status: .runningManualOverride(currentSSID: currentSSID),
                action: .none,
                nextDeadline: nil
            )
        }

        let graceSeconds = config.disconnectGracePeriodSeconds
        let maxAllowedDeadline = now.addingTimeInterval(graceSeconds)
        let effectiveDeadline: Date
        if let existing = pendingQuitDeadline {
            effectiveDeadline = min(existing, maxAllowedDeadline)
        } else {
            effectiveDeadline = maxAllowedDeadline
        }
        pendingQuitDeadline = effectiveDeadline

        if now >= effectiveDeadline {
            pendingQuitDeadline = nil
            return DeskflowAutoConnectEvaluation(
                status: .idleOffNetwork(currentSSID: currentSSID),
                action: .stopSharing,
                nextDeadline: nil
            )
        }

        let remaining = max(0, effectiveDeadline.timeIntervalSince(now))
        return DeskflowAutoConnectEvaluation(
            status: .pendingQuit(
                currentSSID: currentSSID,
                quitAt: effectiveDeadline,
                remainingSeconds: remaining
            ),
            action: .none,
            nextDeadline: effectiveDeadline
        )
    }

    // MARK: - Formatting

    /// Compact countdown text for pending auto-quit banners (e.g. `"4:32"`, `"45s"`).
    public static func formatCountdown(seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(seconds)))
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        if minutes > 0 {
            return String(format: "%d:%02d", minutes, secs)
        }
        return "\(secs)s"
    }

    /// Concise human-readable status summary for popovers and settings.
    public static func formatStatusSummary(
        status: DeskflowAutoConnectStatus,
        now: Date = Date()
    ) -> String {
        switch status {
        case .disabled:
            return "Auto-connect off"
        case .noTrustedNetworks:
            return "Add a trusted Wi-Fi network"
        case .needsLocationPermission:
            return "Location permission needed to read Wi-Fi name"
        case .connectedTrusted(let ssid):
            return "Auto-connected on \(ssid)"
        case .startFailed(let ssid):
            return "Auto-start failed on \(ssid)"
        case .suppressedManualStop(let ssid):
            return "Paused on \(ssid) (stopped manually)"
        case .pendingQuit(let currentSSID, let quitAt, _):
            let remaining = max(0, quitAt.timeIntervalSince(now))
            let countdown = formatCountdown(seconds: remaining)
            if let currentSSID {
                return "On \(currentSSID) · Quitting in \(countdown)"
            }
            return "Off trusted Wi-Fi · Quitting in \(countdown)"
        case .idleOffNetwork(let currentSSID):
            if let currentSSID {
                return "Standing by on \(currentSSID)"
            }
            return "Standing by (not on trusted Wi-Fi)"
        case .runningManualOverride(let currentSSID):
            if let currentSSID {
                return "Running manually on \(currentSSID)"
            }
            return "Running manually off trusted Wi-Fi"
        }
    }

    // MARK: - Helpers

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func normalizedSSID(_ value: String?) -> String? {
        trimmedNonEmpty(value)?.lowercased()
    }
}
