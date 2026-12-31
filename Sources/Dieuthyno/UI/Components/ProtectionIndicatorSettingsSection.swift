import AppKit
import DieuthynoCore
import SwiftUI

/// Reusable grouped-Form section for hiding the macOS System & App Protection Override menu bar
/// indicator, surfaced in both Quick System Toggles and Menu Bar Hider settings.
public struct ProtectionIndicatorSettingsSection: View {
    private let hider: ProtectionIndicatorHider

    public init(hider: ProtectionIndicatorHider = .shared) {
        self.hider = hider
    }

    public var body: some View {
        SettingsGroup("macOS Protection Override Indicator") {
            HStack(spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { hider.isEnabled },
                        set: { newValue in
                            Task { _ = await hider.setEnabled(newValue) }
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide Protection Override Menu Bar Icon")
                        Text("Hides the blue pill macOS shows while an app uses System & App Protection Override, and the white icon it falls back to. App permissions stay intact.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(hider.isBusy)

                if hider.isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if hider.isEnabled {
                statusRow
            }

            if !hider.missingAccess.isEmpty && hider.isEnabled {
                HStack(spacing: 8) {
                    note(
                        "dieuthyno needs access to \(hider.missingAccess.map(\.displayName).joined(separator: " and ")). macOS asks you to choose each location once.",
                        symbol: "lock.fill",
                        tint: .orange
                    )
                    Spacer(minLength: 8)
                    Button("Allow Access…") {
                        hider.grantMissingAccess()
                    }
                    .controlSize(.small)
                }
            }

            if hider.isEnabled && !hider.isAccessibilityTrusted {
                note(
                    "Without Accessibility access dieuthyno can’t see the menu bar, so it may restart the menu bar to apply changes.",
                    symbol: "info.circle",
                    tint: .secondary
                )
            }

            if let errorMessage = hider.lastErrorMessage {
                note(errorMessage, symbol: "exclamationmark.triangle.fill", tint: .orange)
            }

            if hider.hasLegacyFeatureFlag {
                HStack(spacing: 8) {
                    note(
                        "An earlier version wrote the AX_TRANSPARENCY_INDICATOR feature flag, which macOS 27.3 and later ignore. You can remove it.",
                        symbol: "trash",
                        tint: .secondary
                    )
                    Spacer(minLength: 8)
                    Button("Remove Old Flag") {
                        Task { await hider.removeLegacyFeatureFlag() }
                    }
                    .controlSize(.small)
                    .disabled(hider.isBusy)
                }
            }

            Text("For macOS 27.3 and later. Uses undocumented macOS settings, so a macOS update may stop it working.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            hider.refresh()
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        HStack(spacing: 8) {
            switch hider.isIconVisible {
            case .some(false):
                note("Icon hidden", symbol: "checkmark.circle.fill", tint: .green)
            case .some(true):
                note("Icon still showing, retrying", symbol: "arrow.triangle.2.circlepath", tint: .orange)
            case .none:
                note("Hiding is on", symbol: "checkmark.circle", tint: .secondary)
            }
            Spacer(minLength: 8)
            Button("Reapply") {
                hider.reapply()
            }
            .controlSize(.small)
            .help("Re-applies the settings and restarts the menu bar if the icon is still showing")
        }
    }

    private func note(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
