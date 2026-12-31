//
//  GeneralSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct GeneralSettings: View {
    @State private var screens: [(uuid: String, name: String)] = NSScreen.screens.compactMap { screen in
        guard let uuid = screen.displayUUID else { return nil }
        return (uuid, screen.localizedName)
    }
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var omniaClosedState = OmniaManager.shared.closedNotchState

    @Default(.mirrorShape) var mirrorShape
    @Default(.showEmojis) var showEmojis
    @Default(.gestureSensitivity) var gestureSensitivity
    @Default(.minimumHoverDuration) var minimumHoverDuration
    @Default(.nonNotchHeight) var nonNotchHeight
    @Default(.nonNotchHeightMode) var nonNotchHeightMode
    @Default(.notchHeight) var notchHeight
    @Default(.notchHeightMode) var notchHeightMode
    @Default(.showOnAllDisplays) var showOnAllDisplays
    @Default(.automaticallySwitchDisplay) var automaticallySwitchDisplay
    @Default(.enableGestures) var enableGestures
    @Default(.openNotchOnHover) var openNotchOnHover
    @Default(.closedNotchDefaultView) var closedNotchDefaultView
    @Default(.notchCatStyle) var notchCatStyle
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.enableOmnia) var enableOmnia

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .showOnAllDisplays) {
                    Text("Show on All Displays")
                }
                .onChange(of: showOnAllDisplays) {
                    NotificationCenter.default.post(
                        name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
                Picker("Preferred Display", selection: $coordinator.preferredScreenUUID) {
                    ForEach(screens, id: \.uuid) { screen in
                        Text(screen.name).tag(screen.uuid as String?)
                    }
                }
                .onChange(of: NSScreen.screens) {
                    screens = NSScreen.screens.compactMap { screen in
                        guard let uuid = screen.displayUUID else { return nil }
                        return (uuid, screen.localizedName)
                    }
                }
                .disabled(showOnAllDisplays)

                Defaults.Toggle(key: .automaticallySwitchDisplay) {
                    Text("Automatically Switch Displays")
                }
                    .onChange(of: automaticallySwitchDisplay) {
                        NotificationCenter.default.post(
                            name: Notification.Name.automaticallySwitchDisplayChanged, object: nil)
                    }
                    .disabled(showOnAllDisplays)
            } header: {
                SettingsSectionTitle("Displays")
            }

            Section {
                Picker(
                    selection: $notchHeightMode,
                    label:
                        Text("Notch Height on Notch Displays")
                ) {
                    Text("Match Real Notch Height")
                        .tag(WindowHeightMode.matchRealNotchSize)
                    Text("Match Menu Bar Height")
                        .tag(WindowHeightMode.matchMenuBar)
                    Text("Custom Height")
                        .tag(WindowHeightMode.custom)
                }
                .onChange(of: notchHeightMode) {
                    switch notchHeightMode {
                    case .matchRealNotchSize:
                        notchHeight = 38
                    case .matchMenuBar:
                        notchHeight = 44
                    case .custom:
                        notchHeight = 38
                    }
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
                if notchHeightMode == .custom {
                    Slider(value: $notchHeight, in: 15...45, step: 1) {
                        Text("Custom Notch Size – \(notchHeight, specifier: "%.0f")")
                    }
                    .onChange(of: notchHeight) {
                        NotificationCenter.default.post(
                            name: Notification.Name.notchHeightChanged, object: nil)
                    }
                }
                Picker("Notch Height on Non-Notch Displays", selection: $nonNotchHeightMode) {
                    Text("Match Menu Bar Height")
                        .tag(WindowHeightMode.matchMenuBar)
                    Text("Match Real Notch Height")
                        .tag(WindowHeightMode.matchRealNotchSize)
                    Text("Custom Height")
                        .tag(WindowHeightMode.custom)
                }
                .onChange(of: nonNotchHeightMode) {
                    switch nonNotchHeightMode {
                    case .matchMenuBar:
                        nonNotchHeight = 24
                    case .matchRealNotchSize:
                        nonNotchHeight = 32
                    case .custom:
                        nonNotchHeight = 32
                    }
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
                if nonNotchHeightMode == .custom {
                    Slider(value: $nonNotchHeight, in: 0...40, step: 1) {
                        Text("Custom Notch Size – \(nonNotchHeight, specifier: "%.0f")")
                    }
                    .onChange(of: nonNotchHeight) {
                        NotificationCenter.default.post(
                            name: Notification.Name.notchHeightChanged, object: nil)
                    }
                }
            } header: {
                SettingsSectionTitle("Notch Sizing")
            }

            NotchBehaviour()

            minimisedNotchSettings()

            gestureControls()

            notchHubSettings()
        }
        .toolbar {
            Button("Quit app") {
                NSApp.terminate(self)
            }
            .controlSize(.extraLarge)
        }
        .navigationTitle("General")
        .onChange(of: openNotchOnHover) {
            if !openNotchOnHover {
                enableGestures = true
            }
        }
    }

    @ViewBuilder
    func notchHubSettings() -> some View {
        Section {
            Defaults.Toggle(key: .showDieuthynoInHeader) {
                Text("Show Utility Popover in Open Notch Header")
            }
            Defaults.Toggle(key: .showDieuthynoHUDToasts) {
                Text("Show HUD Toasts in Closed Notch")
            }
        } header: {
            SettingsSectionTitle("Notch Hub")
        } footer: {
            Text("Quick utility controls in the open notch header, plus brief closed-notch toasts for hotkeys and utility events.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    func gestureControls() -> some View {
        Section {
            Defaults.Toggle(key: .enableGestures) {
                Text("Enable Gestures")
            }
                .disabled(!openNotchOnHover)
            if enableGestures {
                Toggle("Change Media with Horizontal Gestures", isOn: .constant(false))
                    .disabled(true)
                Defaults.Toggle(key: .closeGestureEnabled) {
                    Text("Close Gesture")
                }
                Slider(value: $gestureSensitivity, in: 100...300, step: 100) {
                    HStack {
                        Text("Gesture Sensitivity")
                        Spacer()
                        Text(
                            Defaults[.gestureSensitivity] == 100
                                ? "High" : Defaults[.gestureSensitivity] == 200 ? "Medium" : "Low"
                        )
                        .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                SettingsSectionTitle("Gesture Control")
                customBadge(text: "Beta")
            }
        } footer: {
            Text(
                "Two-finger swipe up on notch to close, two-finger swipe down on notch to open when **Open Notch on Hover** option is disabled"
            )
            .multilineTextAlignment(.trailing)
            .foregroundStyle(.secondary)
            .font(.caption)
        }
    }

    @ViewBuilder
    func NotchBehaviour() -> some View {
        Section {
            NotchShortcutRecorder("Toggle Notch Open", name: .toggleNotchOpen)
            Defaults.Toggle(key: .openNotchOnHover) {
                Text("Open Notch on Hover")
            }
            Defaults.Toggle(key: .enableHaptics) {
                    Text("Enable Haptic Feedback")
            }
            Toggle("Remember Last Tab", isOn: $coordinator.openLastTabByDefault)
            if openNotchOnHover {
                Slider(value: $minimumHoverDuration, in: 0...1, step: 0.1) {
                    HStack {
                        Text("Hover Delay")
                        Spacer()
                        Text("\(minimumHoverDuration, specifier: "%.1f")s")
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: minimumHoverDuration) {
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
            }
        } header: {
            SettingsSectionTitle("Notch Behavior")
        }
    }

    @ViewBuilder
    func minimisedNotchSettings() -> some View {
        Section {
            Picker("Default View When Minimised", selection: $closedNotchDefaultView) {
                ForEach(ClosedNotchDefaultView.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .onChange(of: closedNotchDefaultView) { _, newValue in
                if newValue == .music && !coordinator.musicLiveActivityEnabled {
                    coordinator.musicLiveActivityEnabled = true
                }
            }

            if closedNotchDefaultView == .aiUsage
                || closedNotchDefaultView == .omnia
                || closedNotchDefaultView == .face
                || closedNotchDefaultView == .cat
            {
                Defaults.Toggle(key: .closedNotchAllowMusicOverride) {
                    Text("Show Music Live Activity While Playing")
                }
            }

            if closedNotchDefaultView == .cat {
                Picker("Cat Style", selection: $notchCatStyle) {
                    ForEach(NotchCatStyle.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                NotchCatPreviewCard(style: notchCatStyle)
            }

            if closedNotchDefaultView == .aiUsage && !enableAIUsage {
                Text("AI Usage is currently disabled. Enable it in AI Usage settings to show usage when minimised.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if closedNotchDefaultView == .omnia && (!enableOmnia || !omniaClosedState.isSignedIn) {
                Text("Enable and sign in to omnia in omnia settings to show unread counts when minimised.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            SettingsSectionTitle("Minimised Notch")
        } footer: {
            Text(closedNotchDefaultView.description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
