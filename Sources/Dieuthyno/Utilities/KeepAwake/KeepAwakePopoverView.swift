import DieuthynoCore
import SwiftUI

public struct KeepAwakePopoverView: View {
    @Bindable var utility: KeepAwakeUtility
    let openSettings: () -> Void

    public init(utility: KeepAwakeUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.menuBarSymbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                if utility.assertionFailed {
                    assertionErrorBanner
                }

                if utility.status.isSessionActive {
                    activeSessionCard
                }

                presetsSection

                sleepModeSection

                if utility.isPortableMac {
                    closedLidSection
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
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Active Session

    private var assertionErrorBanner: some View {
        DieuthynoBanner(tint: .orange) {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sleep Assertion Failed")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("macOS declined the power assertion. Try stopping and restarting Keep Awake.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)
          }
        }
    }

    @ViewBuilder
    private var activeSessionCard: some View {
        switch utility.status {
        case .activeTimed(let expiresAt, _):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let liveRemaining = max(0, expiresAt.timeIntervalSince(context.date))
                DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius, fill: Color.accentColor.opacity(0.09)) {
                  VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(KeepAwakeStateMachine.formatCountdown(seconds: liveRemaining))
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Spacer()
                        Button("Stop") {
                            utility.stopSession()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        Button("+15m") {
                            utility.extendSession(byMinutes: 15)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button("+1h") {
                            utility.extendSession(byMinutes: 60)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Spacer()

                        Text(utility.configuration.sleepMode.displayName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                  }
                }
            }

        case .activeIndefinite(let trigger):
          DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius, fill: Color.green.opacity(0.1)) {
            HStack(spacing: 8) {
                Image(systemName: symbolName(for: trigger))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 1) {
                    Text(trigger == .manual ? "Keeping Mac Awake" : "Auto-Awake Active")
                        .font(.system(size: 12, weight: .semibold))
                    Text(utility.statusLine)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("Stop") {
                    utility.stopSession()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
          }

        case .pausedLowBattery(let percent, let threshold, _):
          DieuthynoBanner(tint: .orange) {
            HStack(spacing: 8) {
                Image(systemName: "battery.25percent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Paused on Low Battery")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Battery is at \(percent)% (threshold \(threshold)%). Plug in to resume.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button("Stop") {
                    utility.stopSession()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
          }

        case .inactive:
            EmptyView()
        }
    }

    // MARK: - Quick Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Start Session")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(presetButtons, id: \.self) { preset in
                    Button {
                        utility.startSession(preset: preset)
                    } label: {
                        Text(preset.shortLabel)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isPresetActive(preset) ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        isPresetActive(preset) ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var presetButtons: [KeepAwakeDurationPreset] {
        var list = KeepAwakeDurationPreset.quickPresets
        let custom = utility.configuration.customDurationPreset
        if !list.contains(custom) {
            list.append(custom)
        }
        return list
    }

    private func isPresetActive(_ preset: KeepAwakeDurationPreset) -> Bool {
        if case .activeIndefinite(.manual) = utility.status, preset == .indefinite {
            return true
        }
        return false
    }

    // MARK: - Sleep Mode

    private var sleepModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sleep Mode")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Picker("Sleep Mode", selection: $utility.configuration.sleepMode) {
                ForEach(KeepAwakeSleepMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
    }

    // MARK: - Closed Lid

    private var closedLidSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { utility.configuration.keepAwakeWithLidClosed },
                set: { utility.setKeepAwakeWithLidClosed($0) }
            )) {
                Text("Keep Running With Lid Closed")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(utility.lidSleep.isAuthorizing)

            if let text = utility.closedLidStatusText {
                Text(text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(utility.lidSleep.errorMessage == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func symbolName(for trigger: KeepAwakeTrigger) -> String {
        switch trigger {
        case .manual:
            return "infinity"
        case .appRunning:
            return "app.badge.checkmark"
        case .powerAdapter:
            return "powerplug"
        }
    }

    private var iconTint: Color {
        if utility.assertionFailed {
            return .orange
        }
        switch utility.status {
        case .activeIndefinite, .activeTimed:
            return .green
        case .pausedLowBattery:
            return .orange
        case .inactive:
            return .secondary
        }
    }
}
