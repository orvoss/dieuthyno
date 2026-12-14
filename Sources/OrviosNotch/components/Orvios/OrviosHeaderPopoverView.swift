//
//  OrviosHeaderPopoverView.swift
//  boringNotch
//
//  Compact header popover for viewing and toggling live orvios utilities from the open notch.
//

import Defaults
import OrviosCore
import SwiftUI

struct OrviosHeaderPopoverView: View {
    @ObservedObject var orviosManager = OrviosManager.shared
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if let snapshot = orviosManager.snapshot, snapshot.hasUpdate {
                updateBanner(shortSha: snapshot.updateShortSha)
            }

            Divider()
                .opacity(0.35)

            if orviosManager.utilities.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(.secondary)
                    Text("No active utilities reported by orvios.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(orviosManager.utilities) { utility in
                        utilityRow(utility)
                    }
                }
            }

            Divider()
                .opacity(0.35)

            footerRow
        }
        .padding(12)
        .frame(width: 304)
        .foregroundStyle(.white)
        .onAppear {
            orviosManager.refreshState(requestRemoteSync: true)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 1) {
                Text("orvios")
                    .font(.system(size: 13, weight: .semibold))
                if let snapshot = orviosManager.snapshot {
                    Text(headerSubtitle(snapshot))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                orviosManager.openUtilityBar()
                onDismiss()
            } label: {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Open orvios Utility Bar")
        }
    }

    private func headerSubtitle(_ snapshot: OrviosBridgeSnapshot) -> String {
        if snapshot.needsAttention {
            return "Attention needed"
        }
        let active = snapshot.activeUtilitiesCount
        let total = snapshot.utilities.count
        return "\(active) of \(total) active"
    }

    private func updateBanner(shortSha: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.62))

            VStack(alignment: .leading, spacing: 1) {
                Text("orvios update available")
                    .font(.system(size: 11, weight: .semibold))
                if let shortSha, !shortSha.isEmpty {
                    Text("Build \(shortSha)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("Update") {
                orviosManager.installUpdate()
                onDismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(red: 0.45, green: 0.85, blue: 0.62).opacity(0.14))
        )
    }

    private func utilityRow(_ utility: OrviosBridgeUtilitySummary) -> some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint(for: utility).opacity(0.16))
                    .frame(width: 28, height: 28)

                if utility.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: utility.symbolName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tint(for: utility))
                }
            }

            Button {
                orviosManager.openSettings(utilityID: utility.id)
                onDismiss()
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(utility.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if utility.health.needsAttention {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                        }
                    }

                    if let status = resolvedSubtitle(for: utility) {
                        Text(status)
                            .font(.system(size: 10.5))
                            .foregroundStyle(utility.health.needsAttention ? .orange : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(utility.name) settings in orvios")

            if let actionLabel = resolvedActionLabel(for: utility) {
                Button(actionLabel) {
                    orviosManager.performDirectAction(utilityID: utility.id)
                    if utility.id == "quick-note" || utility.id == "maccy-clipboard" {
                        onDismiss()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if utility.canToggle {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { utility.isEnabled },
                        set: { newValue in
                            orviosManager.setUtilityEnabled(id: utility.id, enabled: newValue)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    private func resolvedSubtitle(for utility: OrviosBridgeUtilitySummary) -> String? {
        if utility.id == "maccy-clipboard" && Defaults[.enableMaccyClipboard] && utility.isEnabled {
            return "Integrated in notch Maccy tab"
        }
        return utility.statusText ?? utility.healthLabel
    }

    private func resolvedActionLabel(for utility: OrviosBridgeUtilitySummary) -> String? {
        if utility.id == "maccy-clipboard" && Defaults[.enableMaccyClipboard] {
            return "Tab"
        }
        return utility.directActionLabel
    }

    private func tint(for utility: OrviosBridgeUtilitySummary) -> Color {
        switch utility.health {
        case .active:
            if utility.id == "battery-charge-limit" {
                return (orviosManager.batteryLimit?.isTopUpActive == true) ? .blue : .green
            }
            return .effectiveAccent
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .gray
        }
    }

    private var footerRow: some View {
        HStack {
            Button {
                orviosManager.openSettings(utilityID: nil)
                onDismiss()
            } label: {
                Label("orvios Settings…", systemImage: "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer()

            if let version = orviosManager.snapshot?.appVersion {
                Text("v\(version)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
