import DieuthynoCore
import SwiftUI

public struct MenuBarHiderPopoverView: View {
    @Bindable var utility: MenuBarHiderUtility
    let openSettings: () -> Void

    public init(utility: MenuBarHiderUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    stateCard

                    if let warning = utility.dividerOrderWarning {
                        DieuthynoBanner(tint: .orange, padding: 8) {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                                    .padding(.top, 1)
                                Text(warning)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    quickTogglesSection

                    placementTipRow

                    if utility.hotkeyRegistrationFailed {
                        Text("Shortcut is already in use by another app.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            },
            footerLeading: {
                if let shortcut = utility.configuration.toggleShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
            }
        )
    }

    // MARK: - State Card & Actions

    private var stateCard: some View {
        DieuthynoCard(
            horizontalPadding: 10,
            verticalPadding: 10,
            cornerRadius: DieuthynoMetrics.tileCornerRadius,
            fill: stateCardBackground
        ) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: stateSymbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(stateTint)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(stateTitle)
                            .font(.system(size: 12, weight: .semibold))
                        Text(stateSubtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }

                HStack(spacing: 6) {
                    Button {
                        utility.toggleHiddenIcons()
                    } label: {
                        Label(primaryButtonTitle, systemImage: primaryButtonSymbol)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!utility.isEnabled)

                    if utility.configuration.useAlwaysHiddenSection {
                        Button {
                            utility.toggleAllIcons()
                        } label: {
                            Text(utility.revealState == .expandedAll ? "Hide All" : "Show All")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(!utility.isEnabled)
                    }
                }
            }
        }
    }

    // MARK: - Quick Toggles

    private var quickTogglesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto-Rehide")
                        .font(.system(size: 12, weight: .medium))
                    Text("Collapse automatically after \(Int(utility.configuration.autoRehideDelaySeconds.rounded()))s")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $utility.configuration.autoRehideEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hover to Expand")
                        .font(.system(size: 12, weight: .medium))
                    Text("Reveal hidden icons on toggle hover")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $utility.configuration.expandOnHover)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Placement Tip

    private var placementTipRow: some View {
        DieuthynoCard(horizontalPadding: 8, verticalPadding: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text("Hold ⌘ and drag icons left of the divider; keep dieuthyno on the right.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Styling Helpers

    private var iconTint: Color {
        utility.isEnabled ? utility.descriptor.category.tint : .secondary
    }

    private var stateTint: Color {
        guard utility.isEnabled else { return .secondary }
        return utility.revealState.isExpanded ? .green : .accentColor
    }

    private var stateCardBackground: Color {
        guard utility.isEnabled else { return Color.primary.opacity(0.05) }
        return utility.revealState.isExpanded
            ? Color.green.opacity(0.10)
            : Color.accentColor.opacity(0.09)
    }

    private var stateSymbolName: String {
        guard utility.isEnabled else { return "eye.slash" }
        return utility.revealState.isExpanded ? "eye" : "eye.slash"
    }

    private var stateTitle: String {
        guard utility.isEnabled else { return "Menu Bar Hider Off" }
        switch utility.revealState {
        case .collapsed:
            return "Hidden Icons Collapsed"
        case .expandedHidden:
            return "Hidden Icons Visible"
        case .expandedAll:
            return "All Icons Visible"
        }
    }

    private var stateSubtitle: String {
        guard utility.isEnabled else {
            return "Turn on to add a divider in the menu bar"
        }
        switch utility.revealState {
        case .collapsed:
            return "Icons left of the divider are tucked away"
        case .expandedHidden:
            return utility.configuration.useAlwaysHiddenSection
                ? "Primary hidden section expanded"
                : "Click Hide Icons or outside the bar to collapse"
        case .expandedAll:
            return "Both hidden and always-hidden sections expanded"
        }
    }

    private var primaryButtonTitle: String {
        utility.revealState.isExpanded ? "Hide Icons" : "Show Hidden Icons"
    }

    private var primaryButtonSymbol: String {
        utility.revealState.isExpanded ? "eye.slash" : "eye"
    }
}
