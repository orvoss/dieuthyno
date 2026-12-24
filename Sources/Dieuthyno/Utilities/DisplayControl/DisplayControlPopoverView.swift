import DieuthynoCore
import SwiftUI

public struct DisplayControlPopoverView: View {
    @Bindable var utility: DisplayControlUtility
    let openSettings: () -> Void

    public init(utility: DisplayControlUtility, openSettings: @escaping () -> Void) {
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
            headerAccessory: {
                if utility.isEnabled {
                    DieuthynoIconButton(
                        symbolName: "arrow.clockwise",
                        tooltip: "Re-scan external displays",
                        isBusy: utility.isProbingDisplays
                    ) {
                        utility.refreshDisplays()
                    }
                }
            },
            content: {
                popoverContent
            },
            footerLeading: {
                Text(footerSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        )
    }

    @ViewBuilder
    private var popoverContent: some View {
        if utility.isEnabled {
            if utility.externalDisplays.isEmpty {
                emptyDisplaysView
            } else {
                VStack(spacing: 10) {
                    ForEach(utility.externalDisplays) { display in
                        displayCard(display)
                    }
                }
            }

            if utility.configuration.interceptsAnyMediaKey && !utility.permissionManager.isTrusted {
                AccessibilityPermissionBanner(
                    permissionManager: utility.permissionManager,
                    reason: "Grant Accessibility for native brightness/volume keys.",
                    onGrant: { utility.requestAccessibilityPermission() },
                    onReset: { utility.resetAndRequestAccessibilityPermission() }
                )
            }
        } else {
            DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
                Text("Turn on Display Control to adjust external monitor brightness and speaker volume via DDC/CI or software dimming.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var emptyDisplaysView: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
          HStack(spacing: 10) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("No External Displays")
                    .font(.system(size: 12, weight: .semibold))
                Text("Connect an external monitor to control brightness and volume.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
    }

    private func displayCard(_ display: ExternalDisplayState) -> some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10, cornerRadius: DieuthynoMetrics.tileCornerRadius) {
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(display.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(display.controlMode.badgeLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(display.supportsDDC ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(display.supportsDDC ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08))
                    )
            }

            // Brightness slider
            sliderRow(
                symbol: "sun.max.fill",
                value: Binding(
                    get: { display.brightness },
                    set: { utility.setBrightness($0, for: display.id, showOSD: false) }
                ),
                disabled: display.controlMode == .unavailable
            )

            // Optional contrast slider
            if utility.configuration.showContrastSlider && display.supportsDDC {
                sliderRow(
                    symbol: "circle.lefthalf.filled",
                    value: Binding(
                        get: { display.contrast },
                        set: { utility.setContrast($0, for: display.id) }
                    ),
                    disabled: false
                )
            }

            // Speaker volume slider (DDC displays with audio volume VCP support only)
            if display.supportsDDC && display.supportsAudioVolume {
                HStack(spacing: 8) {
                    Button {
                        utility.toggleMute(for: display.id, showOSD: false)
                    } label: {
                        Image(systemName: display.isMuted || display.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(display.isMuted ? .orange : .secondary)
                            .frame(width: 16)
                    }
                    .buttonStyle(.plain)
                    .help(display.isMuted ? "Unmute monitor speakers" : "Mute monitor speakers")

                    Slider(
                        value: Binding(
                            get: { display.isMuted ? 0 : display.volume },
                            set: { utility.setVolume($0, for: display.id, showOSD: false) }
                        ),
                        in: 0...1
                    )
                    .controlSize(.small)

                    Text("\(Int(((display.isMuted ? 0 : display.volume) * 100).rounded()))%")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
            }
          }
        }
    }

    private func sliderRow(symbol: String, value: Binding<Double>, disabled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            Slider(value: value, in: 0...1)
                .controlSize(.small)
                .disabled(disabled)

            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private var footerSummary: String {
        guard utility.isEnabled else { return "Off" }
        let count = utility.externalDisplays.count
        if count == 0 {
            return "DDC/CI & software dimming"
        }
        return count == 1 ? "1 external display" : "\(count) external displays"
    }

    private var iconTint: Color {
        utility.isEnabled ? utility.descriptor.category.tint : .secondary
    }
}
