//
//  BoringHeader.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 04/08/24.
//

import Defaults
import SwiftUI

struct BoringHeader: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var upstreamManager = UpstreamUpdateManager.shared
    @ObservedObject var hostActions = NotchHostActions.shared
    @ObservedObject var dieuthynoState = DieuthynoManager.shared.notchState
    @StateObject var tvm = ShelfStateViewModel.shared
    @State private var showUpstreamPopover = false
    @State private var showForkUpdatePopover = false
    @State private var showDieuthynoPopover = false
    @State private var copiedMergePrompt = false
    @Default(.enableDieuthynoIntegration) private var enableDieuthynoIntegration
    @Default(.showDieuthynoInHeader) private var showDieuthynoInHeader
    var body: some View {
        HStack(spacing: 0) {
            HStack {
                if (!tvm.isEmpty || coordinator.alwaysShowTabs) && (Defaults[.boringShelf] || Defaults[.showCalendar] || Defaults[.enableMaccyClipboard] || Defaults[.enableAIUsage] || Defaults[.enableOmnia] || Defaults[.enableProtonPass]) {
                    TabSelectionView()
                } else if vm.notchState == .open {
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .zIndex(2)

            if vm.notchState == .open {
                Rectangle()
                    .fill(NSScreen.screen(withUUID: coordinator.selectedScreenUUID)?.safeAreaInsets.top ?? 0 > 0 ? .black : .clear)
                    .frame(width: vm.closedNotchSize.width)
                    .mask {
                        NotchShape()
                    }
            }

            HStack(spacing: 4) {
                if vm.notchState == .open {
                    if isHUDType(coordinator.sneakPeek.type) && coordinator.sneakPeek.show && Defaults[.showOpenNotchHUD] {
                        OpenNotchHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    } else {
                        if Defaults[.showMirror] {
                            Button(action: {
                                vm.toggleCameraPreview()
                            }) {
                                HeaderIconButtonLabel(systemName: "web.camera")
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        if hostActions.updateSnapshot.hasUpdate || hostActions.updateSnapshot.isBusy {
                            let update = hostActions.updateSnapshot
                            Button(action: {
                                showForkUpdatePopover.toggle()
                            }) {
                                HStack(spacing: 3) {
                                    if update.isBusy {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                    } else {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    Text(update.isDownloading
                                         ? "\(Int((update.downloadProgress * 100).rounded()))%"
                                         : (update.isInstalling ? "…" : "Update"))
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                }
                                .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.62))
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.45, green: 0.85, blue: 0.62).opacity(0.16))
                                        .overlay(
                                            Capsule()
                                                .stroke(Color(red: 0.45, green: 0.85, blue: 0.62).opacity(0.45), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(PlainButtonStyle())
                            .help("New build available from orvoss/dieuthyno")
                            .popover(isPresented: $showForkUpdatePopover, arrowEdge: .bottom) {
                                let liveUpdate = hostActions.updateSnapshot
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("DIEUTHYNO UPDATE")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.62))
                                        Spacer()
                                        if let shortSha = liveUpdate.shortSha, !shortSha.isEmpty {
                                            Text(shortSha)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    if !liveUpdate.title.isEmpty {
                                        Text(liveUpdate.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }

                                    ForEach(Array(liveUpdate.noteLines.prefix(3).enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    if liveUpdate.isDownloading {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ProgressView(value: liveUpdate.downloadProgress)
                                                .progressViewStyle(.linear)
                                            Text("Downloading \(Int((liveUpdate.downloadProgress * 100).rounded()))%…")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    } else if liveUpdate.isInstalling {
                                        HStack(spacing: 6) {
                                            ProgressView()
                                                .controlSize(.small)
                                            Text("Verifying & relaunching…")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    } else if let err = liveUpdate.errorMessage {
                                        Text(err)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.red)
                                            .lineLimit(4)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                            .help(err)
                                    }

                                    Divider()

                                    HStack(spacing: 8) {
                                        if liveUpdate.isDownloading {
                                            Button("Cancel") {
                                                hostActions.cancelUpdate?()
                                            }
                                            .controlSize(.small)
                                        } else {
                                            Button("Update & Relaunch") {
                                                hostActions.downloadAndInstallUpdate?()
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            .disabled(liveUpdate.isInstalling)
                                        }

                                        Spacer()

                                        Button("Release Notes") {
                                            hostActions.openReleasePage?()
                                        }
                                        .controlSize(.small)
                                    }
                                }
                                .padding(10)
                                .frame(width: 280)
                            }
                            .onChange(of: showForkUpdatePopover) { _, isPresented in
                                vm.isUpdatePopoverActive = isPresented || showUpstreamPopover
                            }
                        }
                        if Defaults[.enableUpstreamUpdateCheck] && upstreamManager.hasUpdates {
                            Button(action: {
                                showUpstreamPopover.toggle()
                            }) {
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.triangle.merge")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("\(upstreamManager.aheadBy)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                }
                                .foregroundStyle(Color(red: 0.90, green: 0.75, blue: 0.48))
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.90, green: 0.75, blue: 0.48).opacity(0.16))
                                        .overlay(
                                            Capsule()
                                                .stroke(Color(red: 0.90, green: 0.75, blue: 0.48).opacity(0.45), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(PlainButtonStyle())
                            .help("\(upstreamManager.aheadBy) upstream update(s) available from TheBoredTeam/boring.notch")
                            .popover(isPresented: $showUpstreamPopover, arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("UPSTREAM UPDATES")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Color(red: 0.90, green: 0.75, blue: 0.48))
                                        Spacer()
                                        Text("+\(upstreamManager.aheadBy)")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }

                                    ForEach(upstreamManager.commits.prefix(4)) { commit in
                                        HStack(spacing: 6) {
                                            Text(commit.shortSHA)
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                            Text(commit.title)
                                                .font(.system(size: 10.5))
                                                .lineLimit(1)
                                        }
                                    }

                                    Divider()

                                    HStack(spacing: 8) {
                                        Button(copiedMergePrompt ? "Copied!" : "Copy Agent Prompt") {
                                            upstreamManager.copyAgentPrompt()
                                            copiedMergePrompt = true
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                                copiedMergePrompt = false
                                            }
                                        }
                                        .controlSize(.small)

                                        Spacer()

                                        Button("Compare") {
                                            upstreamManager.openCompareInBrowser()
                                        }
                                        .controlSize(.small)
                                    }
                                }
                                .padding(10)
                                .frame(width: 280)
                            }
                            .onChange(of: showUpstreamPopover) { _, isPresented in
                                vm.isUpdatePopoverActive = isPresented || showForkUpdatePopover
                            }
                        }
                        if enableDieuthynoIntegration && showDieuthynoInHeader && dieuthynoState.isConnected {
                            Button(action: {
                                showDieuthynoPopover.toggle()
                            }) {
                                HeaderIconButtonLabel(systemName: showDieuthynoPopover ? "square.grid.2x2.fill" : "square.grid.2x2", isBusy: dieuthynoState.isSpeedtestRunning)
                                    .overlay(alignment: .bottomTrailing) {
                                        if dieuthynoState.needsAttention || dieuthynoState.hasUpdate {
                                            Circle()
                                                .fill(dieuthynoState.needsAttention ? Color.orange : Color(red: 0.45, green: 0.85, blue: 0.62))
                                                .frame(width: 6, height: 6)
                                                .offset(x: -5, y: -5)
                                        }
                                    }
                            }
                            .buttonStyle(PlainButtonStyle())
                            .help("dieuthyno utilities (right-click to hide)")
                            .contextMenu { headerItemsMenu }
                            .popover(isPresented: $showDieuthynoPopover, arrowEdge: .bottom) {
                                DieuthynoHeaderPopoverView(onDismiss: {
                                    showDieuthynoPopover = false
                                })
                            }
                            .onChange(of: showDieuthynoPopover) { _, isPresented in
                                vm.isDieuthynoPopoverActive = isPresented
                            }
                        }
                        if Defaults[.settingsIconInNotch] {
                            Button(action: {
                                DispatchQueue.main.async {
                                    SettingsWindowController.shared.showWindow()
                                }
                                
                            }) {
                                HeaderIconButtonLabel(systemName: "gear")
                            }
                            .buttonStyle(PlainButtonStyle())
                            .contextMenu { headerItemsMenu }
                        }
                        if Defaults[.showBatteryIndicator] {
                            BoringBatteryView(
                                batteryWidth: 30,
                                isCharging: batteryModel.isCharging,
                                isInLowPowerMode: batteryModel.isInLowPowerMode,
                                isPluggedIn: batteryModel.isPluggedIn,
                                levelBattery: batteryModel.levelBattery,
                                maxCapacity: batteryModel.maxCapacity,
                                timeToFullCharge: batteryModel.timeToFullCharge,
                                isForNotification: false
                            )
                        }
                    }
                }
            }
            .font(.system(.headline, design: .rounded))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .zIndex(2)
        }
        .foregroundColor(.gray)
        .environmentObject(vm)
    }

    /// Right-click menu on the header buttons for showing/hiding items without opening Settings.
    @ViewBuilder
    private var headerItemsMenu: some View {
        if enableDieuthynoIntegration {
            Toggle("Show dieuthyno in Header", isOn: $showDieuthynoInHeader)
        }
    }

    func isHUDType(_ type: SneakContentType) -> Bool {
        switch type {
        case .volume, .brightness, .backlight, .mic:
            return true
        default:
            return false
        }
    }
}

/// Round header button face: one glyph size and hit target for every icon on the right.
struct HeaderIconButtonLabel: View {
    let systemName: String
    var isBusy: Bool = false

    var body: some View {
        Circle()
            .fill(.black)
            .frame(width: HeaderIconMetrics.buttonSize, height: HeaderIconMetrics.buttonSize)
            .overlay {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: HeaderIconMetrics.symbolPointSize, weight: .medium))
                        .foregroundColor(.white)
                        .frame(width: HeaderIconMetrics.glyphSize, height: HeaderIconMetrics.glyphSize)
                }
            }
            .contentShape(Circle())
    }
}

#Preview {
    BoringHeader().environmentObject(BoringViewModel())
}
