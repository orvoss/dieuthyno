import SwiftUI

/// Unified Accessibility permission warning banner for utility popovers, including stale-trust reset support.
public struct AccessibilityPermissionBanner: View {
    let permissionManager: AccessibilityPermissionManager
    let reason: String
    let onGrant: () -> Void
    let onReset: () -> Void

    public init(
        permissionManager: AccessibilityPermissionManager,
        reason: String,
        onGrant: @escaping () -> Void,
        onReset: @escaping () -> Void
    ) {
        self.permissionManager = permissionManager
        self.reason = reason
        self.onGrant = onGrant
        self.onReset = onReset
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        reason: String
    ) {
        self.init(
            permissionManager: permissionManager,
            reason: reason,
            onGrant: { permissionManager.requestPermissionPrompt() },
            onReset: { permissionManager.resetAndRequestPermission() }
        )
    }

    public var body: some View {
        let isResetting = permissionManager.isResettingPermission
        let staleAfterUpdate = permissionManager.didUpdateSinceLastTrust
        let primaryTitle = staleAfterUpdate
            ? (isResetting ? "Resetting…" : "Reset & Grant")
            : "Grant Access"

        DieuthynoBanner(tint: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Accessibility Permission Required")
                        .font(.system(size: 11.5, weight: .semibold))
                }

                Text(staleAfterUpdate
                    ? "macOS kept a stale Accessibility entry from a previous build. Reset and re-grant to restore access."
                    : reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let resetError = permissionManager.lastResetError {
                    Text(resetError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button(primaryTitle) {
                        onGrant()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isResetting)

                    if !staleAfterUpdate {
                        Button(isResetting ? "Resetting…" : "Reset Entry") {
                            onReset()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isResetting)
                    }
                }
            }
        }
    }
}

/// Unified Accessibility permission row for utility Settings forms.
public struct AccessibilityPermissionRow: View {
    let permissionManager: AccessibilityPermissionManager
    let grantedDetail: String
    let deniedDetail: String
    let onGrant: () -> Void
    let onReset: () -> Void

    public init(
        permissionManager: AccessibilityPermissionManager,
        grantedDetail: String,
        deniedDetail: String,
        onGrant: @escaping () -> Void,
        onReset: @escaping () -> Void
    ) {
        self.permissionManager = permissionManager
        self.grantedDetail = grantedDetail
        self.deniedDetail = deniedDetail
        self.onGrant = onGrant
        self.onReset = onReset
    }

    public init(
        permissionManager: AccessibilityPermissionManager,
        grantedDetail: String,
        deniedDetail: String
    ) {
        self.init(
            permissionManager: permissionManager,
            grantedDetail: grantedDetail,
            deniedDetail: deniedDetail,
            onGrant: { permissionManager.requestPermissionPrompt() },
            onReset: { permissionManager.resetAndRequestPermission() }
        )
    }

    public var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Accessibility Permission")
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let resetError = permissionManager.lastResetError {
                        Text(resetError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            } icon: {
                Image(systemName: permissionManager.isTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(permissionManager.isTrusted ? .green : .orange)
            }

            Spacer()

            if !permissionManager.isTrusted {
                let isResetting = permissionManager.isResettingPermission
                let primaryTitle = permissionManager.didUpdateSinceLastTrust
                    ? (isResetting ? "Resetting…" : "Reset & Grant")
                    : "Grant Access"

                HStack(spacing: 6) {
                    Button(primaryTitle) {
                        onGrant()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isResetting)

                    if !permissionManager.didUpdateSinceLastTrust {
                        Button(isResetting ? "Resetting…" : "Reset Entry") {
                            onReset()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isResetting)
                    }
                }
            } else {
                Text("Granted")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
    }

    private var statusSubtitle: String {
        if permissionManager.isTrusted {
            return grantedDetail
        }
        if permissionManager.didUpdateSinceLastTrust {
            return "macOS kept a stale Accessibility entry from a previous build. Click Reset & Grant (requires admin authorization) to clear it and re-enable dieuthyno."
        }
        return "\(deniedDetail) If already toggled on in Settings, click Reset Entry."
    }
}
