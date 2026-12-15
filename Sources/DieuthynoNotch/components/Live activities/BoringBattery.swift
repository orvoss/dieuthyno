import SwiftUI
import Defaults
import DieuthynoCore

/// A view that displays the battery status with an icon and charging indicator.
struct BatteryView: View {

    var levelBattery: Float
    var isPluggedIn: Bool
    var isCharging: Bool
    var isInLowPowerMode: Bool
    var batteryWidth: CGFloat = 26
    var isForNotification: Bool
    var chargeLimitPercent: Int? = nil
    var isToppingUp: Bool = false

    var icon: String = "battery.0"

    /// Determines the icon to display when charging.
    var iconStatus: String {
        if isCharging {
            return "bolt"
        }
        else if isPluggedIn {
            return "plug"
        }
        else {
            return ""
        }
    }

    /// Determines the color of the battery based on its status.
    var batteryColor: Color {
        if isToppingUp && isPluggedIn {
            return Color(red: 0.35, green: 0.68, blue: 1.0)
        } else if isInLowPowerMode {
            return .yellow
        } else if levelBattery <= 20 && !isCharging && !isPluggedIn {
            return .red
        } else if isCharging || isPluggedIn || levelBattery == 100 {
            return .green
        } else {
            return .white
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {

            Image(systemName: icon)
                .resizable()
                .fontWeight(.thin)
                .aspectRatio(contentMode: .fit)
                .foregroundColor(.white.opacity(0.5))
                .frame(
                    width: batteryWidth + 1
                )

            RoundedRectangle(cornerRadius: 2.5)
                .fill(batteryColor)
                .frame(
                    width: CGFloat(((CGFloat(CFloat(levelBattery)) / 100) * (batteryWidth - 6))),
                    height: (batteryWidth - 2.75) - 18
                )
                .padding(.leading, 2)

            if let limit = chargeLimitPercent, limit >= 50, limit < 100, !isToppingUp {
                let tickX = 2 + (CGFloat(limit) / 100.0) * (batteryWidth - 6)
                Rectangle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 1.25, height: max(4, (batteryWidth - 2.75) - 16))
                    .offset(x: tickX)
            }

            if iconStatus != "" && (isForNotification || Defaults[.showPowerStatusIcons]) {
                ZStack {
                    Image(iconStatus)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .foregroundColor(.white)
                        .frame(
                            width: 17,
                            height: 17
                        )
                }
                .frame(width: batteryWidth, height: batteryWidth)
            }
        }
    }
}

struct ScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
    }
}

/// A view that displays detailed battery information and settings.
struct BatteryMenuView: View {
    
    var isPluggedIn: Bool
    var isCharging: Bool
    var levelBattery: Float
    var maxCapacity: Float
    var timeToFullCharge: Int
    var isInLowPowerMode: Bool
    var onDismiss: () -> Void

    @Environment(\.openURL) private var openURL
    @ObservedObject var dieuthynoManager = DieuthynoManager.shared
    @State private var sliderLimit: Double = 80
    @State private var isDraggingLimit: Bool = false

    var body: some View {
        let dieuthynoBattery = dieuthynoManager.activeBatteryLimit

        VStack(alignment: .leading, spacing: 14) {

            HStack {
                Text("Battery Status")
                    .font(.headline)
                    .fontWeight(.semibold)
                Spacer()
                Text("\(Int(levelBattery))%")
                    .font(.headline)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            
            VStack(alignment: .leading, spacing: 8) {
                Text("Max Capacity: \(Int(maxCapacity))%")
                    .font(.subheadline)
                    .fontWeight(.regular)
                if isInLowPowerMode {
                    Label("Low Power Mode", systemImage: "bolt.circle")
                        .font(.subheadline)
                        .fontWeight(.regular)
                }
                if isCharging {
                    Label("Charging", systemImage: "bolt.fill")
                        .font(.subheadline)
                        .fontWeight(.regular)
                }
                if isPluggedIn {
                    Label("Plugged In", systemImage: "powerplug.fill")
                        .font(.subheadline)
                        .fontWeight(.regular)
                }
                if timeToFullCharge > 0 {
                    Label("Time to Full Charge: \(timeToFullCharge) min", systemImage: "clock")
                        .font(.subheadline)
                        .fontWeight(.regular)
                }
                if dieuthynoBattery == nil && !isCharging && isPluggedIn && levelBattery >= 80 {
                    Label("Charging on Hold: Desktop Mode", systemImage: "desktopcomputer")
                        .font(.subheadline)
                        .fontWeight(.regular)
                }
            }
            .padding(.vertical, 4)

            if let dieuthynoBattery {
                Divider().opacity(0.35)
                dieuthynoChargeLimitSection(dieuthynoBattery)
            }

            Divider().opacity(0.35)

            HStack(spacing: 10) {
                Button(action: openBatteryPreferences) {
                    Label("Battery Settings", systemImage: "gearshape")
                        .font(.system(size: 12, weight: .regular))
                }
                .buttonStyle(.plain)

                Spacer()

                if dieuthynoBattery != nil {
                    Button {
                        dieuthynoManager.openSettings(utilityID: "battery-charge-limit")
                        onDismiss()
                    } label: {
                        Text("dieuthyno…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
        .padding()
        .frame(width: 292)
        .foregroundColor(.white)
        .onAppear {
            if let limit = dieuthynoManager.activeBatteryLimit?.limitPercent {
                sliderLimit = Double(limit)
            }
            dieuthynoManager.refreshState(requestRemoteSync: true)
        }
        .onChange(of: dieuthynoManager.activeBatteryLimit?.limitPercent) { _, newLimit in
            if let newLimit, !isDraggingLimit {
                sliderLimit = Double(newLimit)
            }
        }
    }

    @ViewBuilder
    private func dieuthynoChargeLimitSection(_ state: DieuthynoBridgeBatteryState) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Charge Limit")
                            .font(.system(size: 12.5, weight: .semibold))

                        Text(state.shortStatusBadge)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(chargeLimitBadgeColor(state))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(chargeLimitBadgeColor(state).opacity(0.18))
                            )
                    }

                    Text("via dieuthyno")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { state.isEnabled },
                        set: { enabled in
                            dieuthynoManager.setUtilityEnabled(id: "battery-charge-limit", enabled: enabled)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            if state.isEnabled {
                if state.isFirmwareBlocked {
                    Text(state.lastErrorMessage ?? "Blocked by macOS firmware.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !state.isHelperInstalled || state.helperNeedsUpdate {
                    HStack(spacing: 8) {
                        Text(state.helperNeedsUpdate ? "Battery helper update needed." : "One-time helper setup required.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button(state.isBusyWithHelper ? "Working…" : (state.helperNeedsUpdate ? "Update" : "Set Up")) {
                            dieuthynoManager.installBatteryHelper()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(state.isBusyWithHelper)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Maximum Charge")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(sliderLimit.rounded()))%")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }

                        Slider(
                            value: $sliderLimit,
                            in: Double(DieuthynoBridgeConstants.minBatteryLimitPercent)...Double(DieuthynoBridgeConstants.maxBatteryLimitPercent),
                            step: 1,
                            onEditingChanged: { editing in
                                isDraggingLimit = editing
                                if !editing {
                                    dieuthynoManager.setBatteryLimit(Int(sliderLimit.rounded()))
                                }
                            }
                        )
                        .controlSize(.small)

                        HStack(spacing: 5) {
                            ForEach(DieuthynoBridgeConstants.batteryPresetLimits, id: \.self) { preset in
                                let isSelected = Int(sliderLimit.rounded()) == preset
                                Button {
                                    sliderLimit = Double(preset)
                                    dieuthynoManager.setBatteryLimit(preset)
                                } label: {
                                    Text("\(preset)%")
                                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? Color.effectiveAccent.opacity(0.28) : Color.white.opacity(0.08))
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if isPluggedIn {
                            Button {
                                dieuthynoManager.toggleBatteryTopUp()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: state.isTopUpActive ? "stop.circle.fill" : "bolt.fill")
                                        .font(.system(size: 10.5))
                                    Text(state.isTopUpActive ? "Cancel Top Up (Return to \(state.limitPercent)%)" : "Top Up to 100% Once")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func chargeLimitBadgeColor(_ state: DieuthynoBridgeBatteryState) -> Color {
        if !state.isEnabled { return .gray }
        if state.isFirmwareBlocked || !state.isHelperInstalled || state.helperNeedsUpdate { return .orange }
        if state.isTopUpActive { return Color(red: 0.42, green: 0.72, blue: 1.0) }
        return Color(red: 0.40, green: 0.86, blue: 0.56)
    }

    private func openBatteryPreferences() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") {
            openURL(url)
            onDismiss()
        }
    }
}

/// A view that displays the battery status and allows interaction to show detailed information.
struct BoringBatteryView: View {
    
    @State var batteryWidth: CGFloat = 26
    var isCharging: Bool = false
    var isInLowPowerMode: Bool = false
    var isPluggedIn: Bool = false
    var levelBattery: Float = 0
    var maxCapacity: Float = 0
    var timeToFullCharge: Int = 0
    @State var isForNotification: Bool = false
    
    @State private var showPopupMenu: Bool = false
    @State private var isPressed: Bool = false
    @State private var isHoveringButton: Bool = false
    @State private var isHoveringPopover: Bool = false
    @State private var hideTask: Task<Void, Never>? = nil

    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var dieuthynoManager = DieuthynoManager.shared

    var body: some View {
        let dieuthynoBattery = dieuthynoManager.activeBatteryLimit
        let activeLimitPercent: Int? = (dieuthynoBattery?.isEnabled == true && dieuthynoBattery?.isReadyToControl == true)
            ? dieuthynoBattery?.limitPercent
            : nil
        let isToppingUp = (dieuthynoBattery?.isEnabled == true && dieuthynoBattery?.isTopUpActive == true)

        Button(action: {
            withAnimation {
                showPopupMenu.toggle()
            }
        }) {
            HStack {
                if Defaults[.showBatteryPercentage] {
                    Text("\(Int32(levelBattery))%")
                        .font(.callout)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                }
                BatteryView(
                    levelBattery: levelBattery,
                    isPluggedIn: isPluggedIn,
                    isCharging: isCharging,
                    isInLowPowerMode: isInLowPowerMode,
                    batteryWidth: batteryWidth,
                    isForNotification: isForNotification,
                    chargeLimitPercent: activeLimitPercent,
                    isToppingUp: isToppingUp
                )
            }
        }
        .buttonStyle(ScaleButtonStyle())
        .popover(
            isPresented: $showPopupMenu,
            arrowEdge: .bottom) {
            BatteryMenuView(
                isPluggedIn: isPluggedIn,
                isCharging: isCharging,
                levelBattery: levelBattery,
                maxCapacity: maxCapacity,
                timeToFullCharge: timeToFullCharge,
                isInLowPowerMode: isInLowPowerMode,
                onDismiss: { 
                    showPopupMenu = false
                }
            )
            .onHover { hovering in
                isHoveringPopover = hovering
                if hovering {
                    hideTask?.cancel()
                    hideTask = nil
                } else {
                    scheduleHideIfNeeded()
                }
            }
        }
        .onChange(of: showPopupMenu) {
            vm.isBatteryPopoverActive = showPopupMenu
        }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
        }
    }

    private func scheduleHideIfNeeded() {
        if isHoveringButton || isHoveringPopover { return }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await MainActor.run { withAnimation { showPopupMenu = false } }
        }
    }
}

#Preview {
    BoringBatteryView(
        batteryWidth: 30,
        isCharging: false,
        isInLowPowerMode: false,
        isPluggedIn: true,
        levelBattery: 80,
        maxCapacity: 100,
        timeToFullCharge: 10,
        isForNotification: false
    ).frame(width: 200, height: 200)
}
